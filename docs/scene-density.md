# Mesh overdraw and ray density

These two prototype views help inspect a frame in the [3D Renderer Debugger](renderer-debugger.md) (spec §7.8 and §8). Choose one in the debugger or request a frame from [papertool](scene-profile.md).

[Install the optional studies](scene-profile.md#optional-studies) before using these aliases.

```sh
swift run papertool profile RayRoom --capture /tmp/room-layers --frame 24 --view overdraw
swift run papertool profile RayRoom --capture /tmp/room-rays --frame 24 --view rayDensity
```

| View | Black | Blue | Green | Yellow | Red |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mesh layers | 0 | 1 | 2 | 4 | 8+ |
| Ray queries | 0 | 1 | 4 | 16 | 64+ |

Colors interpolate logarithmically above one. At edges, multisampling averages counts before color mapping. Amber stripes indicate unavailable data. The prototypes use the existing floating-point color target and lazy diagnostic pipelines. They add no per-pixel storage, global atomics or CPU readback.

## Mesh overdraw

This view draws meshes and instanced copies with depth testing disabled. Each sample that passes face culling and alpha cutoff adds one layer, regardless of opacity. A closed opaque box usually contributes two layers, front and back. A second box behind the first still adds its layers. Check red areas for overlapping geometry, hidden details and dense particles.

The view measures potential overlap. Hardware can reject hidden work during normal rendering. It excludes the backdrop, volumetric clouds, ocean, precipitation, shadow passes and postprocessing.

## Ray density

This view needs ray tracing enabled, a device that supports it and geometry in the acceleration structure. The traced inspection shader counts logical intersection queries for the nearest visible mesh surface, including misses, secondary lighting, transparent shadow tests and any early exits. For example, a smooth box alone in Reflections mode can launch a single query that misses. A rough box in the same mode can launch zero. Raster-only cutouts and particle copies contribute zero. Glass shows the front material's queries, including any transmission query.

The view uses the current inspection quality and pose. Mesh inspection bypasses temporal scaling and progressive still refinement, so sampling can differ from a moving preview or a refined still. Hidden fragments and transparent layers behind the nearest surface are excluded. The count cannot measure traversal complexity, actual hardware invocations or GPU time. Verify suspected costs using the normal view and paired profiles.
