#import <Foundation/Foundation.h>
#include <Python/Python.h>
#include "PyBridge.h"

static PyObject *gEngine = NULL;

static char *copy_ns(NSString *s) {
    return strdup(s ? s.UTF8String : "");
}

/// Converte l'eccezione Python corrente in testo (e la stampa nel log).
static NSString *current_exception_text(void) {
    PyObject *exc = PyErr_GetRaisedException();
    if (exc == NULL) {
        return @"errore Python sconosciuto";
    }
    PyErr_DisplayException(exc);
    NSString *typeName = @"Exception";
    PyObject *name = PyObject_GetAttrString((PyObject *)Py_TYPE(exc), "__name__");
    if (name && PyUnicode_Check(name)) {
        typeName = [NSString stringWithUTF8String:PyUnicode_AsUTF8(name)];
    }
    Py_XDECREF(name);
    NSString *msg = @"";
    PyObject *str = PyObject_Str(exc);
    if (str && PyUnicode_Check(str)) {
        msg = [NSString stringWithUTF8String:PyUnicode_AsUTF8(str)];
    }
    Py_XDECREF(str);
    Py_DECREF(exc);
    PyErr_Clear();
    return [NSString stringWithFormat:@"%@: %@", typeName, msg];
}

static char *status_error(NSString *where, PyStatus status, PyConfig *config) {
    if (config) PyConfig_Clear(config);
    return copy_ns([NSString stringWithFormat:@"%@: %s", where, status.err_msg ? status.err_msg : "?"]);
}

char *tessy_py_init(void) {
    if (gEngine != NULL) return NULL;

    PyStatus status;
    PyPreConfig preconfig;
    PyConfig config;

    NSString *resourcePath = [[NSBundle mainBundle] resourcePath];
    NSString *pythonHome = [resourcePath stringByAppendingPathComponent:@"python"];
    NSString *tag = [NSString stringWithFormat:@"%d.%d", PY_MAJOR_VERSION, PY_MINOR_VERSION];
    NSString *stdlib = [NSString stringWithFormat:@"%@/lib/python%@", pythonHome, tag];
    NSArray<NSString *> *paths = @[
        stdlib,
        [stdlib stringByAppendingPathComponent:@"lib-dynload"],
        [stdlib stringByAppendingPathComponent:@"site-packages"],
        [resourcePath stringByAppendingPathComponent:@"app"],
    ];

    if (![[NSFileManager defaultManager] fileExistsAtPath:stdlib]) {
        return copy_ns([NSString stringWithFormat:@"Libreria Python mancante nell'app (%@)", stdlib]);
    }

    PyPreConfig_InitIsolatedConfig(&preconfig);
    preconfig.utf8_mode = 1;
    preconfig.configure_locale = 1;
    status = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(status)) return status_error(@"Py_PreInitialize", status, NULL);

    PyConfig_InitIsolatedConfig(&config);
    config.buffered_stdio = 0;
    config.write_bytecode = 0;
    config.install_signal_handlers = 1;
    config.module_search_paths_set = 1;
#if PY_VERSION_HEX >= 0x030E0000
    config.use_system_logger = 1;
#endif

    status = PyConfig_SetBytesString(&config, &config.home, pythonHome.UTF8String);
    if (PyStatus_Exception(status)) return status_error(@"PYTHONHOME", status, &config);

    status = PyConfig_Read(&config);
    if (PyStatus_Exception(status)) return status_error(@"PyConfig_Read", status, &config);

    for (NSString *p in paths) {
        wchar_t *w = Py_DecodeLocale(p.UTF8String, NULL);
        status = PyWideStringList_Append(&config.module_search_paths, w);
        PyMem_RawFree(w);
        if (PyStatus_Exception(status)) return status_error(@"PYTHONPATH", status, &config);
    }

    status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) return status_error(@"Py_InitializeFromConfig", status, NULL);

    char *error = NULL;
    gEngine = PyImport_ImportModule("tessy_engine");
    if (gEngine == NULL) {
        error = copy_ns([@"Import tessy_engine: " stringByAppendingString:current_exception_text()]);
    }
    // Rilascio il GIL: da qui in poi ogni chiamata lo riacquisisce dal proprio thread.
    PyEval_SaveThread();
    return error;
}

char *tessy_py_call(const char *func, const char *json_arg) {
    if (gEngine == NULL) {
        return strdup("{\"ok\":false,\"error\":\"Motore Python non avviato\"}");
    }
    PyGILState_STATE gil = PyGILState_Ensure();
    char *out = NULL;
    PyObject *result = PyObject_CallMethod(gEngine, func, "s", json_arg);
    if (result != NULL && PyUnicode_Check(result)) {
        out = strdup(PyUnicode_AsUTF8(result));
    } else {
        NSString *msg = result == NULL ? current_exception_text() : @"risposta non valida dal motore";
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"ok": @NO, @"error": msg} options:0 error:nil];
        out = copy_ns([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
    }
    Py_XDECREF(result);
    PyGILState_Release(gil);
    return out;
}

void tessy_py_free(char *ptr) {
    free(ptr);
}
