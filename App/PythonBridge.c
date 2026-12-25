#include "PythonBridge.h"
#if __has_include(<Python/Python.h>)
#include <Python/Python.h>
#else
#include <Python.h>
#endif
#include <TargetConditionals.h>
#include <stdlib.h>
#include <string.h>

static char *failure(const char *text) {
    PyObject *dict = Py_BuildValue("{s:O,s:s,s:s}", "ok", Py_False, "code", "unknown", "error", text);
    PyObject *json = dict ? PyImport_ImportModule("json") : NULL;
    PyObject *out = json ? PyObject_CallMethod(json, "dumps", "O", dict) : NULL;
    const char *utf8 = out ? PyUnicode_AsUTF8(out) : NULL;
    char *copy = strdup(utf8 ? utf8 : "{\"ok\":false,\"code\":\"unknown\",\"error\":\"Python error\"}");
    Py_XDECREF(out);
    Py_XDECREF(json);
    Py_XDECREF(dict);
    PyErr_Clear();
    return copy;
}

static char *current_exception(void) {
    PyObject *exc = PyErr_GetRaisedException();
    PyObject *text = exc ? PyObject_Repr(exc) : NULL;
    const char *utf8 = text ? PyUnicode_AsUTF8(text) : NULL;
    char *result = failure(utf8 ? utf8 : "Unknown Python error");
    Py_XDECREF(text);
    Py_XDECREF(exc);
    return result;
}

char *stash_python_start(const char *home, const char *const *paths, int path_count) {
    PyPreConfig pre;
    PyPreConfig_InitIsolatedConfig(&pre);
    pre.utf8_mode = 1;
    PyStatus status = Py_PreInitialize(&pre);
    if (PyStatus_Exception(status)) return strdup(status.err_msg ? status.err_msg : "Python pre-init failed");

    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.write_bytecode = 0;
    config.install_signal_handlers = 0;
#if TARGET_OS_IPHONE
    config.use_system_logger = 1;
#endif
    if (home) status = PyConfig_SetBytesString(&config, &config.home, home);
    if (!PyStatus_Exception(status)) status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) return strdup(status.err_msg ? status.err_msg : "Python failed to start");

    PyObject *sys_path = PySys_GetObject("path");  // borrowed
    for (int i = path_count - 1; sys_path && i >= 0; i--) {
        PyObject *path = PyUnicode_DecodeFSDefault(paths[i]);
        if (path) PyList_Insert(sys_path, 0, path);
        Py_XDECREF(path);
    }
    PyErr_Clear();
    PyEval_SaveThread();  // Release the GIL so any thread can call in.
    return NULL;
}

char *stash_python_call(const char *function, const char *json, int (*callback)(const char *)) {
    PyGILState_STATE gil = PyGILState_Ensure();
    char *result = NULL;
    PyObject *module = PyImport_ImportModule("stash_engine");
    PyObject *value = module ? PyObject_CallMethod(module, function, "sK", json,
                                                   (unsigned long long)(uintptr_t)callback) : NULL;
    const char *utf8 = value ? PyUnicode_AsUTF8(value) : NULL;
    result = utf8 ? strdup(utf8) : current_exception();
    Py_XDECREF(value);
    Py_XDECREF(module);
    PyGILState_Release(gil);
    return result;
}
