// See PythonRuntime.h. The configuration follows CPython's iOS testbed (Python.xcframework from BeeWare's
// Python-Apple-support): isolated, UTF-8, no bytecode written (the app bundle is read-only and signed), output to
// the system log.
#define PY_SSIZE_T_CLEAN
#include <Python/Python.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "PythonRuntime.h"

static pthread_mutex_t start_lock = PTHREAD_MUTEX_INITIALIZER;
static int started = 0;

static char *copy(const char *s) {
    return strdup(s ? s : "");
}

static char *status_error(const char *what, PyStatus status) {
    char buf[512];
    snprintf(buf, sizeof buf, "%s: %s", what, status.err_msg ? status.err_msg : "unknown");
    return copy(buf);
}

char *mp3py_start(const char *home, const char *app) {
    pthread_mutex_lock(&start_lock);
    if (started) {
        pthread_mutex_unlock(&start_lock);
        return NULL;
    }
    PyPreConfig preconfig;
    PyConfig config;
    PyStatus status;
    char *error = NULL;

    PyPreConfig_InitIsolatedConfig(&preconfig);
    preconfig.utf8_mode = 1;
    status = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(status)) {
        error = status_error("Python pre-initialisation", status);
        goto done;
    }

    PyConfig_InitIsolatedConfig(&config);
#ifdef __APPLE__
    config.use_system_logger = 1;
#endif
    config.buffered_stdio = 0;
    config.write_bytecode = 0;
    config.install_signal_handlers = 0;     // the app owns the signals (crash reports)

    status = PyConfig_SetBytesString(&config, &config.home, home);
    if (!PyStatus_Exception(status)) status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) {
        error = status_error("Python initialisation", status);
        goto done;
    }
    // the app's own code first on sys.path (Python computed the rest from home)
    PyObject *sys_path = PySys_GetObject("path");      // borrowed
    PyObject *app_path = PyUnicode_DecodeFSDefault(app);
    if (!sys_path || !app_path || PyList_Insert(sys_path, 0, app_path) != 0) {
        Py_XDECREF(app_path);
        error = copy("Python: could not add the app folder to sys.path");
        PyEval_SaveThread();
        started = 1;                                     // running, but mp3dl will not import: calls say so
        goto done;
    }
    Py_DECREF(app_path);
    // let other threads take Python's lock (every call takes it with PyGILState_Ensure)
    PyEval_SaveThread();
    started = 1;

done:
    pthread_mutex_unlock(&start_lock);
    return error;
}

/// The pending Python exception as text (type: message), cleared.
static char *exception_text(void) {
    PyObject *exc = PyErr_GetRaisedException();
    if (!exc) return copy("unknown Python error");
    PyObject *s = PyObject_Str(exc);
    const char *type = Py_TYPE(exc)->tp_name;
    const char *msg = s ? PyUnicode_AsUTF8(s) : NULL;
    size_t n = strlen(type) + (msg ? strlen(msg) : 0) + 3;
    char *out = malloc(n);
    snprintf(out, n, "%s: %s", type, msg ? msg : "");
    Py_XDECREF(s);
    Py_DECREF(exc);
    PyErr_Clear();
    return out;
}

char *mp3py_call(const char *function, const char *argument, char **error) {
    *error = NULL;
    if (!started) {
        *error = copy("Python is not running");
        return NULL;
    }
    PyGILState_STATE gil = PyGILState_Ensure();
    char *result = NULL;
    PyObject *module = PyImport_ImportModule("mp3dl");
    PyObject *fn = module ? PyObject_GetAttrString(module, function) : NULL;
    PyObject *value = fn ? PyObject_CallFunction(fn, "s", argument) : NULL;
    if (value && PyUnicode_Check(value)) {
        const char *s = PyUnicode_AsUTF8(value);
        if (s) result = copy(s);
    }
    if (!result) {
        *error = PyErr_Occurred() ? exception_text() : copy("mp3dl did not answer with text");
    }
    Py_XDECREF(value);
    Py_XDECREF(fn);
    Py_XDECREF(module);
    PyGILState_Release(gil);
    return result;
}
