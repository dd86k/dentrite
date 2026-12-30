/// Software frames on Wayland, through `wl_shm` buffers on SDL's surface. SDL itself shows software frames there
/// with GL or Vulkan, which loads the whole driver, about 100 MB with Mesa.
module dentrite.wlshm;

import dentrite.backend.software : SoftwareRenderer;
import dentrite.c.sdl;
import dentrite.draw : PixelRect;

version (linux)
{
    import core.sys.posix.poll : POLLIN, poll, pollfd;
    import core.sys.posix.sys.mman : MAP_FAILED, MAP_SHARED, PROT_READ, PROT_WRITE, mmap, munmap;
    import core.sys.posix.unistd : closeFile = close, ftruncate;
    import core.time : Duration, MonoTime, msecs;
    import dentrite.c.wayland;
    import dentrite.log;
    import std.string : fromStringz;

    /// Longest wait for the compositor, which sends nothing for a covered window. SDL waits as long with GL.
    private enum Duration patience = 50.msecs;

    /// Pixels shared with the compositor.
    private struct Buffer
    {
        wl_proxy* proxy; /// wl_buffer, null for an unused slot
        uint[] pixels;   /// 0xAARRGGBB, rows top first
        int width;       /// width in pixels
        int height;      /// height in pixels
        ulong revision;  /// `SoftwareRenderer.revision` it holds, 0 for none
        bool held;       /// the compositor may still read it
    }

    /// Shows software frames in one SDL window. Its events come on a queue of their own, so SDL never sees them.
    final class ShmSurface
    {
        private SDL_Window* win;       /// window drawn to
        private bool vsync;            /// wait until the compositor wants a frame
        private uint format;           /// WL_SHM_FORMAT_* of the buffers
        private wl_display* display;   /// SDL's connection
        private wl_event_queue* queue; /// queue for the objects below
        private wl_proxy* registry;    /// globals
        private wl_proxy* shm;         /// wl_shm global
        private wl_proxy* surface;     /// SDL's wl_surface, with new objects on `queue`
        private wl_proxy* frame;       /// callback for when to draw next, null once it came
        private Buffer[3] buffers;     /// one shown, one drawn, one more when the compositor is slow

        /// Presenter for `win`, waiting for vertical blank if `vsync`. Null when not on Wayland or on failure.
        static ShmSurface open(SDL_Window* win, bool vsync)
        {
            uint props = SDL_GetWindowProperties(win);
            void* display = SDL_GetPointerProperty(props, "SDL.window.wayland.display", null);
            void* surface = SDL_GetPointerProperty(props, "SDL.window.wayland.surface", null);
            if (display is null || surface is null || loadWayland() == false)
            {
                return null;
            }
            ShmSurface s = new ShmSurface;
            s.win = win;
            s.vsync = vsync;
            s.format = (SDL_GetWindowFlags(win) & SDL_WINDOW_TRANSPARENT) != 0 ? WL_SHM_FORMAT_ARGB8888
                : WL_SHM_FORMAT_XRGB8888;
            s.display = cast(wl_display*) display;
            if (s.start(surface) == false)
            {
                s.close();
                return null;
            }
            return s;
        }

        /// Binds wl_shm and wraps SDL's `target`. False on failure.
        private bool start(void* target)
        {
            queue = wl_display_create_queue(display);
            wl_proxy* w = queue is null ? null : cast(wl_proxy*) wl_proxy_create_wrapper(display);
            if (w is null)
            {
                return false;
            }
            wl_proxy_set_queue(w, queue);
            registry = wl_proxy_marshal_flags(w, WL_DISPLAY_GET_REGISTRY, wl_registry_interface,
                wl_proxy_get_version(w), 0, null);
            wl_proxy_wrapper_destroy(w);
            if (registry is null)
            {
                return false;
            }
            wl_proxy_add_listener(registry, &shmRegistryListener, cast(void*) this);
            if (wl_display_roundtrip_queue(display, queue) < 0 || shm is null)
            {
                return false;
            }
            surface = cast(wl_proxy*) wl_proxy_create_wrapper(target);
            if (surface is null)
            {
                return false;
            }
            wl_proxy_set_queue(surface, queue);
            return true;
        }

        /// Shows the last frame of `r`, whose revision `shown` is on screen, and updates `shown`. Does nothing
        /// while the window is hidden.
        void present(SoftwareRenderer r, ref ulong shown)
        {
            // NOTE: a buffer on a surface SDL has not shown yet is a protocol error, which ends the connection.
            if (r.pixels.length == 0 || (SDL_GetWindowFlags(win) & SDL_WINDOW_HIDDEN) != 0)
            {
                shown = 0;
                return;
            }
            if (vsync)
            {
                MonoTime end = MonoTime.currTime + patience;
                while (frame !is null && readEvents(end))
                {
                }
            }
            uint ver = wl_proxy_get_version(surface);
            if (r.revision != shown)
            {
                Buffer* b = freeBuffer(r.width, r.height);
                if (b is null)
                {
                    logLine(Severity.warning, "no wl_shm buffer, frame skipped");
                    return;
                }
                r.areasSince(b.revision, (PixelRect a) {
                    foreach (size_t y; a.y .. a.y + a.h)
                    {
                        size_t from = y * r.width + a.x;
                        swapRedBlue(b.pixels[from .. from + a.w], r.pixels[from .. from + a.w]);
                    }
                });
                b.revision = r.revision;
                b.held = true;
                wl_proxy_marshal_flags(surface, WL_SURFACE_ATTACH, null, ver, 0, b.proxy, 0, 0);
                // NOTE: SDL adds damage for the whole surface in its own frame callback, see LIMITATIONS.md
                if (ver >= 4)
                {
                    r.areasSince(shown, (PixelRect a) {
                        wl_proxy_marshal_flags(surface, WL_SURFACE_DAMAGE_BUFFER, null, ver, 0, a.x, a.y, a.w, a.h);
                    });
                }
                else
                {
                    wl_proxy_marshal_flags(surface, WL_SURFACE_DAMAGE, null, ver, 0, 0, 0, int.max, int.max);
                }
                shown = r.revision;
            }
            else if (vsync == false)
            {
                return;
            }
            // an unchanged frame still asks when to draw the next
            if (vsync && frame is null)
            {
                frame = wl_proxy_marshal_flags(surface, WL_SURFACE_FRAME, wl_callback_interface, ver, 0, null);
                if (frame !is null)
                {
                    wl_proxy_add_listener(frame, &frameListener, cast(void*) this);
                }
            }
            wl_proxy_marshal_flags(surface, WL_SURFACE_COMMIT, null, ver, 0);
            wl_display_flush(display);
        }

        /// Buffer of `width` x `height` the compositor is done with, or null.
        private Buffer* freeBuffer(int width, int height)
        {
            MonoTime end = MonoTime.currTime + patience;
            wl_display_dispatch_queue_pending(display, queue);
            do
            {
                foreach (ref Buffer b; buffers)
                {
                    if (b.held)
                    {
                        continue;
                    }
                    if (b.proxy !is null && b.width == width && b.height == height)
                    {
                        return &b;
                    }
                    release(b);
                    return allocate(b, width, height) ? &b : null;
                }
            }
            while (readEvents(end));
            return null;
        }

        /// Makes the unused `b` a buffer of `width` x `height`. False on failure.
        private bool allocate(ref Buffer b, int width, int height)
        {
            int bytes = width * height * 4;
            int fd = memfd_create("dentrite", MFD_CLOEXEC);
            if (fd < 0)
            {
                return false;
            }
            scope (exit)
            {
                closeFile(fd);
            }
            if (ftruncate(fd, bytes) != 0)
            {
                return false;
            }
            void* p = mmap(null, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
            if (p == MAP_FAILED)
            {
                return false;
            }
            b.pixels = (cast(uint*) p)[0 .. bytes / 4];
            wl_proxy* pool = wl_proxy_marshal_flags(shm, WL_SHM_CREATE_POOL, wl_shm_pool_interface, 1, 0, null, fd,
                bytes);
            if (pool !is null)
            {
                b.proxy = wl_proxy_marshal_flags(pool, WL_SHM_POOL_CREATE_BUFFER, wl_buffer_interface, 1, 0, null, 0,
                    width, height, width * 4, format);
                wl_proxy_marshal_flags(pool, WL_SHM_POOL_DESTROY, null, 1, WL_MARSHAL_FLAG_DESTROY);
            }
            if (b.proxy is null)
            {
                release(b);
                return false;
            }
            wl_proxy_add_listener(b.proxy, &bufferListener, &b);
            b.width = width;
            b.height = height;
            return true;
        }

        /// Frees the buffer in `b`, if any.
        private void release(ref Buffer b)
        {
            if (b.proxy !is null)
            {
                wl_proxy_marshal_flags(b.proxy, WL_BUFFER_DESTROY, null, 1, WL_MARSHAL_FLAG_DESTROY);
            }
            if (b.pixels.length > 0)
            {
                munmap(b.pixels.ptr, b.pixels.length * 4);
            }
            b = Buffer.init;
        }

        /// Waits for events until `end` and runs those on `queue`. False if none came or the connection broke.
        private bool readEvents(MonoTime end)
        {
            if (wl_display_prepare_read_queue(display, queue) != 0)
            {
                return wl_display_dispatch_queue_pending(display, queue) >= 0;
            }
            wl_display_flush(display);
            pollfd p = pollfd(wl_display_get_fd(display), POLLIN);
            long left = (end - MonoTime.currTime).total!"msecs";
            if (left <= 0 || poll(&p, 1, cast(int) left) <= 0)
            {
                wl_display_cancel_read(display);
                return false;
            }
            return wl_display_read_events(display) >= 0 && wl_display_dispatch_queue_pending(display, queue) >= 0;
        }

        /// Frees the buffers and the queue. Before SDL destroys the window.
        void close()
        {
            foreach (ref Buffer b; buffers)
            {
                release(b);
            }
            foreach (wl_proxy** p; [&frame, &shm, &registry])
            {
                if (*p !is null)
                {
                    wl_proxy_destroy(*p);
                    *p = null;
                }
            }
            if (surface !is null)
            {
                wl_proxy_wrapper_destroy(surface);
                surface = null;
            }
            if (queue !is null)
            {
                wl_event_queue_destroy(queue);
                queue = null;
            }
        }
    }

    /// Registry events.
    private __gshared wl_registry_listener shmRegistryListener = wl_registry_listener(&onShmGlobal,
        &onShmGlobalRemove);
    /// Buffer events.
    private __gshared wl_buffer_listener bufferListener = wl_buffer_listener(&onBufferRelease);
    /// Frame callback events.
    private __gshared wl_callback_listener frameListener = wl_callback_listener(&onFrameDone);

    // NOTE: C linkage gives these their plain names, which must not match those in `deadkeys.d`.
    private extern (C) nothrow @nogc
    {
        /// Anonymous file, or -1.
        int memfd_create(const(char)* name, uint flags);

        enum uint MFD_CLOEXEC = 1; /// `memfd_create` flag

        /// Binds wl_shm at version 1.
        void onShmGlobal(void* data, wl_proxy* registry, uint name, const(char)* iface, uint version_)
        {
            ShmSurface s = cast(ShmSurface) data;
            if (s.shm is null && fromStringz(iface) == "wl_shm")
            {
                s.shm = wl_proxy_marshal_flags(registry, WL_REGISTRY_BIND, wl_shm_interface, 1, 0, name,
                    wl_shm_interface.name, 1, null);
            }
        }

        /// Ignored.
        void onShmGlobalRemove(void* data, wl_proxy* registry, uint name)
        {
        }

        /// Marks the buffer as free to draw into.
        void onBufferRelease(void* data, wl_proxy* proxy)
        {
            (cast(Buffer*) data).held = false;
        }

        /// Ends the wait for the next frame.
        void onFrameDone(void* data, wl_proxy* proxy, uint time)
        {
            wl_proxy_destroy(proxy);
            (cast(ShmSurface) data).frame = null;
        }
    }
}
else
{
    /// Stands in where there is no `wl_shm`, `open` always gives null.
    final class ShmSurface
    {
        /// Null.
        static ShmSurface open(SDL_Window* win, bool vsync)
        {
            return null;
        }

        /// Never called.
        void present(SoftwareRenderer r, ref ulong shown)
        {
        }

        /// Never called.
        void close()
        {
        }
    }
}

/// Copies `src` to `dst` with red and blue swapped. Same lengths.
private void swapRedBlue(uint[] dst, const(uint)[] src)
{
    foreach (size_t i, uint p; src)
    {
        dst[i] = (p & 0xff00ff00) | (p & 0xff) << 16 | (p >> 16 & 0xff);
    }
}

// Red and blue trade places, green and alpha stay.
unittest
{
    uint[2] dst;
    swapRedBlue(dst, [0x80332211, 0xff0000ff]);
    assert(dst == [0x80112233, 0xffff0000]);
}
