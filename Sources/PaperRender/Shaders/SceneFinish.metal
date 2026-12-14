// Keep the ordinary traced pipeline free of additional shadow intersections
// and material lobes. Only scenes that use them select this variant.
#define TANGO_TRACED 1
#define TANGO_FINISH 1
#pragma clang diagnostic ignored "-Wunused-function"
#include "Scene.metal"
