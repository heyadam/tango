// Keep discard out of ordinary surfaces so hardware can reject hidden pixels
// before expensive lighting and ray tests.
#define TANGO_CUTOUT 1
#pragma clang diagnostic ignored "-Wunused-function"
#include "Scene.metal"
