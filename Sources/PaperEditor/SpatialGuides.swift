extension PatchGuide {
    static let spatial: [String: PatchGuide] = {
        let xyz = ["x": "Right along X.", "y": "Up along Y.", "z": "Forward along Z."]
        let position = xyz.merging(["position": "XYZ as one array. Split 3D Vector separates the coordinates."]) { a, _ in a }
        let object = "The object's name or stable ID. Add from the Scene Inspector to keep the link through renames."
        let spring = ["response": "Seconds per oscillation. Shorter springs move faster.",
                      "damping": "1 settles without overshoot. Smaller values bounce."]
        let camera = ["yaw": "Angle around the target in degrees.", "pitch": "Degrees above the horizon.", "distance": "Distance to the target."]
        func plus(_ a: [String: String], _ b: [String: String]) -> [String: String] { a.merging(b) { _, v in v } }
        let math = ["3d", "xyz", "vector", "spatial"]
        let scene = ["3d", "scene", "object", "world"]
        return [
            "modelAnimation": PatchGuide("Play the rigid motion in an imported model. Cable Progress to Animation Progress.",
                tip: "For a crossfade, cable Second Pose and Pose Blend to their matching model inputs.",
                inputs: ["play": "Pause without losing the pose.", "duration": "Seconds for a complete traversal.",
                         "speed": "Playback multiplier. Seek to 1 to start in reverse with a negative speed.",
                         "loop": "Wrap around at the end.", "seek": "Change to jump to a fraction from 0 to 1.",
                         "reset": "Return to Seek.", "second": "Another position in the same timeline.", "blend": "Weight of Second Pose."],
                outputs: ["progress": "Position on the file timeline.", "second": "Second position.", "blend": "Mix from the first pose to the second.",
                          "finished": "Fires once when playback reaches an end."], tags: scene + ["usd", "animation", "scrub"]),
            "vector3D": PatchGuide("Pack three numbers into a single array. A vector travels down one cable, even inside a loop.",
                tip: "Connect two vectors to Distance 3D.", inputs: xyz, outputs: ["vector": "An array ordered X, Y, Z."], tags: math),
            "split3D": PatchGuide("Read the first three numbers from an array. Missing coordinates are zero.",
                inputs: ["vector": "An array ordered X, Y, Z."], outputs: xyz, tags: math),
            "distance3D": PatchGuide("Measure the straight line between two positions in the same coordinate system.",
                inputs: ["a": "Starting point.", "b": "End point."],
                outputs: ["distance": "Length in scene units.", "direction": "Unit vector toward B, or zero when the points coincide."], tags: math + ["proximity"]),
            "transform3D": PatchGuide("Move a local point into its parent's coordinates using the scene's Z, X, Y rotation order.",
                inputs: ["point": "Local XYZ point.", "translation": "Offset after rotation.", "rotation": "Angles around X, Y, Z in degrees.",
                         "scale": "Three multipliers applied first. The default leaves every axis unchanged."], outputs: position, tags: math),
            "lookAt": PatchGuide("Aim an object's positive Z axis, or calculate the orbit angles for a camera looking back toward the target.",
                tip: "Send the target coordinates to Camera Target X, Y and Z as well.",
                inputs: ["from": "Position of the object or camera.", "target": "Point to look at."],
                outputs: plus(camera, ["rotationX": "Object tilt in degrees.", "rotationY": "Object turn in degrees."]), tags: math + ["aim", "camera"]),
            "path3D": PatchGuide("Move along a cubic Bézier curve. The handles shape the curve and speed along it.",
                tip: "Drive Progress with Easing Animation and send X, Y, Z to a group.",
                inputs: ["progress": "0 at the start, 1 at the end.", "start": "First position.", "first": "Handle leaving Start.",
                         "second": "Handle approaching End.", "end": "Last position."],
                outputs: plus(position, ["tangent": "Change in position per unit of progress."]), tags: math + ["bezier", "curve", "motion"]),
            "spring3D": PatchGuide("Start at Target and chase subsequent changes without losing velocity.",
                inputs: plus(spring, ["target": "Moving destination in XYZ."]),
                outputs: plus(position, ["velocity": "XYZ speed in units per second.", "animating": "On until all axes settle."]), tags: math + ["animation"]),
            "cameraFollow": PatchGuide("Follow a position with spring motion. Wire X, Y and Z to the camera's target inputs.",
                inputs: plus(spring, ["target": "World position to follow.", "offset": "World offset added before smoothing."]),
                outputs: position, tags: scene + ["camera", "tracking"]),
            "orbitCamera": PatchGuide("Connect Pan and Pinch to orbit and zoom. Each gesture picks up where the previous one left off.",
                tip: "Wire all three outputs to the Scene camera. Double Tap can reset the shot.",
                inputs: plus(camera, ["drag": "Pan Translation in points.", "down": "Pan's Panning output.", "velocity": "Pan Velocity in points per second.",
                    "scale": "Scale from Pinch.", "pinching": "Pinching from the same gesture.", "sensitivity": "Turn per point of travel.",
                    "inertia": "Time for coasting speed to drop to 37%. Zero stops immediately.", "reset": "Return to the input angles and distance."]),
                outputs: camera, tags: scene + ["camera", "pan", "zoom", "pinch"]),
            "sceneObject": PatchGuide("Read the last displayed object pose, including cables and parent transforms. World coordinates include the whole group chain.",
                inputs: ["target": object], outputs: plus(position, ["rotation": "Local XYZ angles in degrees.", "scale": "Local XYZ multipliers.",
                    "valid": "The spatial object exists.", "visible": "The object and its parent groups are shown."]), tags: scene),
            "project3D": PatchGuide("Map a point into the Scene view in logical points, measured from the top left. Use In Frame to hide a label beyond the edges.",
                inputs: ["target": object + " Leave empty for world coordinates.", "point": "XYZ relative to Target, or in world space."],
                outputs: ["point": "Scene view position.", "x": "Points from the left.", "y": "Points from the top.", "depth": "Forward distance from the camera.",
                    "valid": "The target can be projected in front of the camera.", "inside": "Inside the camera frustum. Other objects may cover it."], tags: scene + ["label", "screen"]),
            "unproject3D": PatchGuide("Find the intersection of a camera ray with an infinite plane.",
                inputs: ["point": "Position from the top left of the Scene view.", "origin": "World XYZ on the plane.", "normal": "Direction perpendicular to the plane."],
                outputs: plus(position, ["valid": "The ray crosses the plane ahead of the camera."]), tags: scene + ["screen", "ray"]),
            "surfaceSample": PatchGuide("Follow a point on an animated Ocean or a plane. Plane samples use the flat base surface.",
                inputs: ["target": object, "x": "Local horizontal distance from the center.", "z": "Local forward distance from the center."],
                outputs: plus(position, ["normal": "World direction perpendicular to the surface.", "valid": "The selected surface is available."]), tags: scene + ["water", "ocean"]),
            "drag3D": PatchGuide("Grab the closest matching object or group. Its parent coordinates stay at the last position on release.",
                tip: "Cable X, Y and Z to the same object's position. Use Position with a 3D Spring for softer motion.",
                inputs: ["target": object, "axis": "Free moves parallel to the screen. X, Y and Z constrain motion in parent space."],
                outputs: plus(position, ["down": "On while the object is grabbed.", "released": "Pulses when the grab ends."]), tags: scene + ["touch", "move"]),
        ]
    }()
}

extension PatchGuide {
    static let dynamics: [String: PatchGuide] = {
        let position = ["position": "XYZ as one array.", "x": "Horizontal coordinate.", "y": "Height.", "z": "Forward coordinate."]
        let contact = ["hit": "Pulses on first contact.", "touching": "A surface touches the sphere.",
                       "normal": "XYZ direction away from the surface.", "contact": "World point of contact.",
                       "impact": "Incoming speed perpendicular to the contact."]
        let list = "Chain Collider outputs here for up to 64 obstacles in the same coordinates."
        let tags = ["3d", "physics", "dynamics", "motion"]
        return [
            "collider3D": PatchGuide("Describe a stationary or patch-driven obstacle. Use a 3D Vector for Center, Size or Normal.",
                tip: "Connect the default plane to Rigid Body for a floor at zero.",
                inputs: ["shape": "A plane, sphere, upright capsule or axis-aligned box.", "center": "Center or a point on the plane.",
                         "size": "Box dimensions or capsule height along Y including caps.", "radius": "Sphere or capsule radius.",
                         "normal": "The plane's outward direction. The default points up.", "colliders": list],
                outputs: ["colliders": "Incoming surfaces plus this obstacle."], tags: tags + ["obstacle", "floor"]),
            "collision3D": PatchGuide("Sense overlap without changing movement. The deepest overlap supplies the contact.",
                tip: "Connect Hit to Haptic to feel a dragged object meet a wall.",
                inputs: ["position": "Sphere center.", "radius": "Sphere radius.", "colliders": list, "velocity": "Speed along X, Y and Z."],
                outputs: contact, tags: tags + ["trigger", "hit"]),
            "rigidBody3D": PatchGuide("Simulate a sphere in steps of 1/120 second. A body at rest sleeps. Spin is independent of contacts. Very fast bodies can cross thin obstacles in one step.",
                tip: "Send X, Y, Z to a sphere twice the radius across. Wire a Collider into Colliders and a Tap into Reset.",
                inputs: ["start": "Center at launch and reset.", "velocity": "Starting velocity in units per second.", "radius": "Collision radius.",
                    "mass": "Mass in kilograms.", "gravity": "Acceleration vector. Defaults to Earth gravity along negative Y.",
                    "force": "Continuous push in newtons.", "impulse": "Momentum added each evaluation. Connect the Impulse outlet of Force / Impulse.",
                    "colliders": list, "bounce": "Fraction of normal speed retained on impact, from 0 to 1.",
                    "friction": "Tangential resistance at contacts, from 0 to 1.", "spin": "Rotation rates in degrees per second.",
                    "running": "Off pauses time.", "reset": "Restore starting position, angles and velocity."],
                outputs: position.merging(contact) { _, b in b }.merging(["velocity": "Current XYZ velocity.", "rotation": "XYZ angles in degrees."]) { _, b in b },
                tags: tags + ["bounce", "gravity", "marble"]),
            "force3D": PatchGuide("Multiply a direction by Strength and add another vector. Use either a continuous output or a pulse-driven impulse.",
                inputs: ["direction": "XYZ vector, up by default.", "strength": "Scale the direction.", "apply": "Fire the impulse for this tick.", "add": "An additional force."],
                outputs: ["force": "Continuous force.", "impulse": "The force value during Apply, otherwise zero."], tags: tags + ["throw"]),
            "attractor3D": PatchGuide("Pull toward a target with a softened inverse-square force. Use the same coordinate system for both positions.",
                inputs: ["position": "Body position.", "target": "Attraction center.", "strength": "Negative repels.", "softening": "Distance that softens the force near the center."],
                outputs: ["force": "Wire to Rigid Body or add to another force."], tags: tags + ["magnet"]),
            "constraint3D": PatchGuide("Limit a position around Anchor. Spring passes the position through and supplies a force toward the rest length.",
                inputs: ["mode": "Fixed locks, Hinge traces a circle, Tether limits distance, Spring restores length.", "position": "Free XYZ position.",
                         "anchor": "Fixed center.", "length": "Radius or rest length.", "axis": "Normal of the hinge circle.", "stiffness": "Force per unit of displacement."],
                outputs: position.merging(["force": "Restoring force toward the constrained position."]) { _, b in b }, tags: tags + ["hinge", "tether"]),
            "noise3D": PatchGuide("Sample a smooth field of seeded values. The same position and seed always give the same result.",
                tip: "Cable Time to one axis of a 3D Vector to drift through the field.",
                inputs: ["point": "XYZ sample position.", "frequency": "Cells per scene unit.", "seed": "Integer that selects the field."],
                outputs: ["value": "Interpolated value between −1 and 1."], tags: tags + ["procedural", "random"]),
        ]
    }()
}
