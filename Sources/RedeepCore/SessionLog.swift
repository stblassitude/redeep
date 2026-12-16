import os

/// Session diagnostics in the unified log (Console.app, or
/// `/usr/bin/log show --predicate 'subsystem == "com.stblassitude.redeep"'`).
/// Notice level, so the entries are kept and can be read after the fact.
///
/// Development (debug) builds only: release builds use a disabled log, so
/// the calls stay in place but write nothing.
#if DEBUG
public let sessionLog = Logger(subsystem: "com.stblassitude.redeep", category: "session")
#else
public let sessionLog = Logger(OSLog.disabled)
#endif
