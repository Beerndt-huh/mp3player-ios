// The embedded Python interpreter (the downloader's yt-dlp), seen from Swift through the bridging header. Two calls
// only: start it once, then call a function of the app's module `mp3dl` with one text argument (JSON) and get
// text (JSON) back. Any thread may call `mp3py_call`; calls take turns on Python's lock.
#ifndef PythonRuntime_h
#define PythonRuntime_h

/// Starts the interpreter. home: <app>/python (the standard library and site-packages), app: <app>/app (mp3dl.py).
/// Returns NULL when it runs (also when it was started already), else an error message (free it with free()).
char *mp3py_start(const char *home, const char *app);

/// Calls mp3dl.<function>(argument) and returns its string result (free it with free()), or NULL with *error set
/// to a message (free it with free()).
char *mp3py_call(const char *function, const char *argument, char **error);

#endif
