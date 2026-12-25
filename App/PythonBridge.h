#ifndef PythonBridge_h
#define PythonBridge_h

/// Starts the interpreter once. `home` may be NULL (used only by the Mac test tool).
/// Returns NULL on success, or an error message the caller must free().
char *stash_python_start(const char *home, const char *const *paths, int path_count);

/// Calls stash_engine.<function>(json, callback). Returns a JSON string the caller must free().
char *stash_python_call(const char *function, const char *json, int (*callback)(const char *));

#endif
