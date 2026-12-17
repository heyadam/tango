# Inspect a frozen 3D frame

The Mac [3D Renderer Debugger](renderer-debugger.md) supports the prototype inspection workflow in product spec §7.8 and §8. Inspection lives in one running Viewer. Nothing is added to the document.

## Find the source of a defect

1. In **Prototype → 3D Renderer Debugger…**, choose a display such as Roughness. Pause on the defect with **Freeze Frame**.
2. Drag the divider to compare the normal and diagnostic images. Click either side of the picture to pick a solid object at that position. The scope marks the last click.
3. Check the scene, object ID, shape, shared material, local texture dimensions and **Material inputs**. The inspector uses resolved values, including overrides and inherited material values. For example, if the front box has a broken inherited normal map, the inspector identifies the front box and its source material and flags the unreadable map.
4. In **Normal frame intermediates**, choose an available stage to see what was present before grading. Resume to return to live playback. Changing display or closing the panel also releases inspection state.

A click uses the frozen viewport, layer transforms, clip bounds, camera and model geometry. It works on solid objects even when they have touch picking disabled. The intersection follows editor geometry rules. It ignores 2D artwork, postprocessing, particles and volumes, and uses flat footprints for displaced planes and water. A transparent foreground surface can win a hit. Effects and antialiased edges may not correspond to a unique object. Texture dimensions describe the package image header. External sources, GPU mip levels and model-internal texture sizes can be unavailable.

## Read the evidence

- Fallback warnings quote the renderer's reason for the scene. A resting preview or intentional raster inspection alone does not trigger a warning.
- A budget warning requires at least three GPU durations over 1000/60 ms among the last ten timed renders. The window may include several display modes. It uses the live profiler's successful timed samples. It cannot establish presentation drops or identify which shader was expensive.
- Available images include scene radiance, the background before transmission, depth of field and the two bloom scales. The inspector reads actual normal-frame color targets. Radiance can represent a single jittered sample during refinement. The thumbnails convert linear light to sRGB and clip highlights. Stage dimensions refer to the source texture.
- Freeze performs a synchronous readback. At most twelve CPU thumbnails are kept across all scenes, with a maximum side of 512 pixels. Each freeze uses a temporary Core Image context. No intermediate texture is retained by the panel and the live renderer allocates no additional targets for inspection. **Save Images and Metadata…** exports the ordinary paired capture. Intermediate thumbnails and click state stay local to the panel.

## Verification

Run `MTL_DEBUG_LAYER=1 swift test --filter FrameInspectorTests` on the Mac. The tests cover an occluding object with a missing inherited map, source image dimensions, viewport changes after freeze, recent GPU misses, fallback reasons, the normal intermediates while displaying a diagnostic, and cleanup on resume and close.
