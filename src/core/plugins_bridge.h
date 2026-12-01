#ifndef PZ_PLUGINS_BRIDGE_H
#define PZ_PLUGINS_BRIDGE_H
#include <stddef.h>
typedef struct pz_js pz_js;
pz_js *pz_js_create(void);
void pz_js_destroy(pz_js *p);
int pz_js_eval(pz_js *p, const char *source, size_t len, const char *filename);
int pz_js_load(pz_js *p, const char *source, size_t len, const char *filename);
char *pz_js_call(pz_js *p, const char *request, size_t len);
typedef const char *(*pz_js_host_call)(void *opaque, const char *input, size_t len, size_t *out_len);
typedef int (*pz_js_host_cancel)(void *opaque);
char *pz_js_run_script(pz_js *p, const char *source, size_t len, void *opaque,
                       pz_js_host_call host_call, pz_js_host_cancel host_cancel);
char *pz_js_cell(pz_js *p, const char *source, size_t len, void *opaque, pz_js_host_cancel host_cancel);
const char *pz_js_error(pz_js *p);
void pz_js_free_string(char *s);
#endif
