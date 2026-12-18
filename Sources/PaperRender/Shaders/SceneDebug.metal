// Separate entry points keep inspection branches out of production shaders.
// The cutout path handles both regular meshes (cutoff zero) and masked ones.
#define TANGO_DEBUG 1
#define TANGO_CUTOUT 1
#pragma clang diagnostic ignored "-Wunused-function"
#include "Scene.metal"
