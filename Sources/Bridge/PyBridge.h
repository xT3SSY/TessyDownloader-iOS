#ifndef PyBridge_h
#define PyBridge_h

/// Avvia l'interprete Python incorporato. Ritorna NULL se ok, altrimenti un messaggio d'errore (da liberare con tessy_py_free).
char *tessy_py_init(void);

/// Chiama tessy_engine.<func>(json_arg) e ritorna la stringa JSON risultante (da liberare con tessy_py_free).
char *tessy_py_call(const char *func, const char *json_arg);

void tessy_py_free(char *ptr);

#endif
