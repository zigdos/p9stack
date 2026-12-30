/* FreeType built in on Windows and macOS: its functions by number */
#define T(f) extern void f(void);
#include "freetype_names.h"
#undef T
#define T(f) f,
static void *const table[] = {
#include "freetype_names.h"
};
void *const *freetype_table(void) {
    return table;
}
