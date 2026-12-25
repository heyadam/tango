// Reflections quality has no occlusion or shadow rays. Specialize the
// opaque pipeline to keep those intersections out of the shader entirely.
#define TANGO_TRACED 1
#define TANGO_REFLECTIONS 1
#pragma clang diagnostic ignored "-Wunused-function"
#include "Scene.metal"
