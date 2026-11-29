// The scene's fragment shader with rays, `scene_fragment_traced`: Scene.metal again with
// TANGO_TRACED 1. Everything else the traced pipelines use (the vertex functions) comes
// from Scene.metal itself; only a GPU that traces rays makes a pipeline from this one.
#define TANGO_TRACED 1
// The helpers only the other entry points use are compiled here too, and left unused.
#pragma clang diagnostic ignored "-Wunused-function"
#include "Scene.metal"
