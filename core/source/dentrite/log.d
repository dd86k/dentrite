/// Messages from dentrite and SDL, written to stderr unless the app sets a sink with `setLogSink`.
module dentrite.log;

import core.atomic : atomicLoad, atomicStore;
import std.conv : text;
import std.stdio : stderr;

/// How serious a message is.
enum Severity
{
    trace,    /// step by step detail
    debug_,   /// for debugging, such as input events with DENTRITE_LOG_INPUT
    info,     /// normal operation
    warning,  /// something is off and dentrite works around it
    error,    /// something failed
    critical, /// the app cannot go on
}

/// Receives a message from `from`, "dentrite" or "SDL", as one line without its newline.
/// NOTE: may run on several threads at once, SDL's own included.
alias LogSink = void function(Severity severity, string from, const(char)[] text) nothrow;

/// Sends every message to `sink`, null for stderr. Any thread, best before opening a window.
void setLogSink(LogSink sink) nothrow @nogc
{
    atomicStore(logSink, sink);
}

/// Sends `args` from dentrite, converted to text and joined, to the sink.
void logLine(Args...)(Severity severity, Args args) nothrow
{
    string s;
    try
    {
        s = text(args);
    }
    catch (Exception ex)
    {
        s = "message not converted: " ~ ex.msg;
    }
    logFrom(severity, "dentrite", s);
}

/// Sends `text` from `from` to the sink, for a library forwarding its own messages.
void logFrom(Severity severity, string from, const(char)[] text) nothrow
{
    LogSink sink = atomicLoad(logSink);
    if (sink is null)
    {
        sink = &toStderr;
    }
    sink(severity, from, text);
}

/// Writes "from: text" to stderr, the sink without `setLogSink`.
private void toStderr(Severity severity, string from, const(char)[] text) nothrow
{
    try
    {
        stderr.writeln(from, ": ", text);
    }
    catch (Exception)
    {
    }
}

/// Sink from `setLogSink`, null for stderr.
private shared LogSink logSink;

/// Last message a test sink got.
version (unittest) private __gshared string gotLine;

/// Test sink keeping "severity from text" in `gotLine`.
version (unittest) private void keepLine(Severity severity, string from, const(char)[] text) nothrow
{
    try
    {
        gotLine = .text(severity, " ", from, " ", text);
    }
    catch (Exception)
    {
    }
}

// logLine joins its arguments and reaches the sink set with setLogSink
unittest
{
    setLogSink(&keepLine);
    scope (exit)
    {
        setLogSink(null);
    }
    logLine(Severity.warning, "popup ", 3, " failed");
    assert(gotLine == "warning dentrite popup 3 failed");
    logFrom(Severity.error, "SDL", "no display");
    assert(gotLine == "error SDL no display");
}
