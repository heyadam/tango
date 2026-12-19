// What a scene is drawn from, worked out on the CPU as `SceneSurface.draw` does it
// (Sources/PaperRender/SceneRenderer.swift): the scene's uniforms, each object's parts with
// what they are made of, emitters, clouds, the glowing objects that light the others, and
// the order everything is drawn in. No GL here, so it is tested in Node.

import {
  type Mat4,
  type SceneObject,
  type SceneUse,
  type Vec3,
  PARTICLE_SHAPES,
  MOST_PARTICLES,
  boolOf,
  cameraPosition,
  clamp,
  colorOf,
  direction,
  environmentFile,
  identity,
  invert,
  isOrthographic,
  isFiniteMatrix,
  linear,
  modelName,
  mul,
  objectNumber,
  objectSize,
  objectValue,
  placements,
  NOT_DRAWN,
  projectionMatrix,
  sceneNumber,
  sceneValue,
  shapeNamed,
  textOf,
  textureName,
  transpose,
  viewMatrix,
  whole,
} from "./model.ts";

/** What stands round a scene when it is not an HDRI (`SceneRendering.Surroundings`). */
export interface Surroundings {
  zenith: Vec3;
  horizon: Vec3;
  ground: Vec3;
  lamps: Array<{ direction: Vec3; color: Vec3; tightness: number }>;
  /** 1 Softbox, 2 Alpenglow: drawn in a way of their own (`scene_surroundings`). */
  profile?: number;
}

export function surroundings(name: string): Surroundings {
  switch (name.toLowerCase()) {
    case "softbox":
      return {
        zenith: [0.48, 0.56, 0.74], horizon: [0.11, 0.13, 0.22], ground: [0.07, 0.055, 0.09], profile: 1,
        lamps: [
          { direction: [-0.58, 0.78, 0.52], color: [5.8, 5.5, 5.2], tightness: 18 },
          { direction: [0.83, 0.26, 0.36], color: [2.8, 3.6, 5.3], tightness: 34 },
          { direction: [-0.04, 0.52, -0.85], color: [6.4, 4.8, 3.9], tightness: 24 },
        ],
      };
    case "alpenglow":
      return { zenith: [0.085, 0.25, 0.53], horizon: [1.2, 0.62, 0.34], ground: [0.2, 0.095, 0.06], lamps: [], profile: 2 };
    case "daylight":
      return { zenith: [0.22, 0.42, 0.9], horizon: [0.75, 0.85, 1], ground: [0.3, 0.28, 0.25], lamps: [{ direction: [0.4, 0.8, 0.4], color: [10, 9.5, 8.5], tightness: 200 }] };
    case "sunset":
      return {
        zenith: [0.15, 0.2, 0.45], horizon: [1, 0.5, 0.25], ground: [0.12, 0.08, 0.08],
        lamps: [{ direction: [0.7, 0.12, 0.5], color: [12, 6, 2.5], tightness: 120 }, { direction: [-0.6, 0.5, -0.4], color: [0.5, 0.6, 1.2], tightness: 10 }],
      };
    case "night":
      return {
        zenith: [0.01, 0.015, 0.04], horizon: [0.04, 0.05, 0.09], ground: [0.01, 0.01, 0.015],
        lamps: [{ direction: [-0.4, 0.6, 0.5], color: [1.2, 1.4, 2], tightness: 150 }, { direction: [0.8, 0.1, -0.3], color: [1.5, 0.8, 0.3], tightness: 25 }],
      };
    default:
      return {
        zenith: [0.5, 0.5, 0.53], horizon: [0.34, 0.34, 0.36], ground: [0.14, 0.14, 0.15],
        lamps: [
          { direction: [-0.5, 0.7, 0.6], color: [5, 5, 5], tightness: 30 },
          { direction: [0.8, 0.2, 0.5], color: [1.2, 1.2, 1.3], tightness: 12 },
          { direction: [0, 0.5, -1], color: [2.5, 2.5, 2.5], tightness: 20 },
        ],
      };
  }
}

/** `SceneUniforms`, as the shaders' uniforms of the same names. */
export interface SceneUniforms {
  viewProjection: Mat4;
  inverseViewProjection: Mat4;
  camera: number[];
  lightDirection: number[];
  lightColor: number[];
  zenith: number[];
  horizon: number[];
  ground: number[];
  lampDirection: number[];
  lampColor: number[];
  settings: number[];
  glowPlace: number[];
  glowColor: number[];
  environment: number[];
}

/** `ObjectUniforms`. */
export interface ObjectUniforms {
  model: Mat4;
  normal: Mat4;
  color: number[];
  material: number[];
  emission: number[];
  surface: number[];
  volume: number[];
  maps: number[];
}

/** `ParticleUniforms`. */
export interface ParticleUniforms {
  spread: number[];
  velocity: number[];
  look: number[];
  timing: number[];
  part: Mat4;
  partNormal: Mat4;
}

/** One thing to draw (`ScenePart`): which mesh, where it stands in its object, what it is made of. */
export interface Part {
  mesh: string;
  transform: Mat4;
  color: Vec3 | null;
  metalness: number | null;
  roughness: number | null;
  /** Texture keys; the color one is sRGB. */
  picture: string | null;
  normalMap: string | null;
  armMap: string | null;
  isOpen: boolean;
}

export interface Item {
  part: Part;
  uniforms: ObjectUniforms;
  particles: ParticleUniforms | null;
  count: number;
  cloud: boolean;
}

export interface Plan {
  scene: SceneUniforms;
  backdrop: boolean;
  bloom: number;
  /** Solid things, the nearest first. */
  solid: Item[];
  /** Clear and soft things, emitters and clouds over them, the furthest first. */
  clear: Item[];
  /** The scene has clouds: the solid things' depth is kept for them to stop at. */
  clouds: boolean;
}

/** What the baked data says a name stands for; every lookup may find nothing. */
export interface Resolver {
  /** The mesh of a shape made in code. */
  shape(shape: string): string | null;
  /** A model's parts, by the name a scene gives. */
  model(name: string): Part[] | null;
  /** A Texture's maps, or a Poly Haven model's own. */
  material(name: string): { baseColor: string | null; normal: string | null; arm: string | null } | null;
  modelMaps(name: string): { baseColor: string | null; normal: string | null; arm: string | null } | null;
  /** Whether an HDRI is there for the Environment's name. */
  hasEnvironment(name: string): boolean;
}

export const isSolid = (u: ObjectUniforms): boolean => u.material[2]! >= 0.999 && u.material[3]! <= 0.001 && u.surface[1]! <= 0.001;

export function sceneUniforms(scene: SceneUse, aspect: number, hasEnvironment: boolean): SceneUniforms {
  const viewProjection = mul(projectionMatrix(scene, aspect), viewMatrix(scene));
  const inverse = invert(viewProjection);
  const turn = sceneNumber(scene, "environmentRotation");
  const eye = cameraPosition(scene);
  const toLight = direction(sceneNumber(scene, "lightYaw"), sceneNumber(scene, "lightPitch"));
  const strength = clamp(sceneNumber(scene, "lightIntensity"), 0, 1000);
  const tint = linear(colorOf(sceneValue(scene, "lightColor")));
  const around = surroundings(textOf(sceneValue(scene, "environment")));
  const lampDirection: number[] = [];
  const lampColor: number[] = [];
  for (let i = 0; i < 3; i++) {
    const lamp = around.lamps[i];
    if (lamp) {
      const l = Math.hypot(...lamp.direction);
      lampDirection.push(lamp.direction[0] / l, lamp.direction[1] / l, lamp.direction[2] / l, lamp.tightness);
      lampColor.push(...lamp.color, 0);
    } else {
      lampDirection.push(0, 1, 0, 1);
      lampColor.push(0, 0, 0, 0);
    }
  }
  return {
    viewProjection,
    inverseViewProjection: inverse && isFiniteMatrix(inverse) ? inverse : identity(),
    // w 0: an orthographic camera, which sees everything from the one direction.
    camera: [eye[0], eye[1], eye[2], isOrthographic(scene) ? 0 : 1],
    lightDirection: [toLight[0], toLight[1], toLight[2], 0],
    lightColor: [tint[0] * strength, tint[1] * strength, tint[2] * strength, 0],
    zenith: [...around.zenith, around.profile ?? 0],
    horizon: [...around.horizon, 0],
    ground: [...around.ground, 0],
    lampDirection,
    lampColor,
    settings: [clamp(sceneNumber(scene, "exposure"), 0, 1000), 0, 0, 0],
    glowPlace: new Array<number>(16).fill(0),
    glowColor: new Array<number>(16).fill(0),
    environment: [hasEnvironment ? 1 : 0, (Number.isFinite(turn) ? turn % 360 : 0) * (Math.PI / 180), clamp(sceneNumber(scene, "environmentIntensity"), 0, 1000), 0],
  };
}

function particleUniforms(object: SceneObject, part: Mat4, partNormal: Mat4): ParticleUniforms {
  const n = (input: string, low: number, high: number): number => clamp(objectNumber(object, input), low, high);
  const time = objectNumber(object, "time");
  return {
    spread: [n("spreadX", 0, 1e4), n("spreadY", 0, 1e4), n("spreadZ", 0, 1e4), 0],
    velocity: [n("velocityX", -1e4, 1e4), n("velocityY", -1e4, 1e4), n("velocityZ", -1e4, 1e4), 0],
    look: [n("size", 0, 1e3), n("sizeRange", 0, 1), n("stretch", 0, 1e3), n("sway", 0, 1e3)],
    timing: [Math.fround(Number.isFinite(time) ? time % 100_000 : 0), whole(objectNumber(object, "seed")) & 0xffff, 0, 0],
    part,
    partNormal,
  };
}

/** Everything about drawing a scene that is not GL, in the order it is drawn. */
export function plan(scene: SceneUse, aspect: number, resolve: Resolver): Plan {
  const file = environmentFile(scene);
  const uniforms = sceneUniforms(scene, aspect, file !== null && resolve.hasEnvironment(file));
  const draws: Item[] = [];
  const emitters: Item[] = [];
  const clouds: Item[] = [];
  const glows: Array<{ place: Vec3; size: number; light: Vec3 }> = [];
  const plain = (shape: string, isOpen: boolean): Part[] => {
    const mesh = resolve.shape(shape);
    return mesh ? [{ mesh, transform: identity(), color: null, metalness: null, roughness: null, picture: null, normalMap: null, armMap: null, isOpen }] : [];
  };
  const placed = placements(scene);
  for (const object of scene.objects) {
    if (NOT_DRAWN.includes(object.shape)) continue;
    const where = placed.get(object.id);
    if (!where || !where.visible) continue;
    const place = where.world;
    const strength = clamp(objectNumber(object, "emission"), 0, 1000);
    const drawnBefore = draws.length;
    const count = object.shape === "particles" ? Math.min(Math.max(whole(objectNumber(object, "count")), 0), MOST_PARTICLES) : 0;
    const named = modelName(object);
    let made: Part[];
    if (object.shape === "model" || (object.shape === "particles" && named !== null)) {
      made = (named !== null ? resolve.model(named) : null) ?? [];
    } else if (object.shape === "cloud") {
      made = plain("box", false);
    } else if (object.shape === "particles") {
      const asked = shapeNamed(textOf(objectValue(object, "particle")));
      const shape = asked !== null && PARTICLE_SHAPES.includes(asked) ? asked : "sphere";
      made = plain(shape, shape === "plane");
    } else {
      made = plain(object.shape, object.shape === "plane");
    }
    let material: { baseColor: string | null; normal: string | null; arm: string | null } | null = null;
    if (object.shape !== "cloud") {
      const texture = textureName(object);
      if (texture !== null) material = resolve.material(texture);
      else if ((object.shape === "model" || object.shape === "particles") && named !== null && named.trim().startsWith("polyhaven:")) material = resolve.modelMaps(named);
      if (material && !material.baseColor && !material.normal && !material.arm) material = null;
    }
    const textured = material?.baseColor != null;
    for (const original of made) {
      const part: Part = { ...original };
      if (material) {
        if (material.baseColor) {
          part.picture = material.baseColor;
          part.color = [1, 1, 1];
        }
        part.normalMap = material.normal ?? part.normalMap;
        part.armMap = material.arm ?? part.armMap;
      }
      const model = object.shape === "particles" ? place : mul(place, part.transform);
      const stored = (input: string) => object.values[input];
      const color: Vec3 = stored("color") ? linear(colorOf(stored("color"))) : (part.color ?? linear(colorOf(objectValue(object, "color"))));
      const fromMap = part.armMap === null ? 0 : (stored("roughness") ? 0 : 1) + (stored("metalness") ? 0 : 2);
      const metalness = stored("metalness") ? clamp(objectNumber(object, "metalness"), 0, 1) : (part.metalness ?? clamp(objectNumber(object, "metalness"), 0, 1));
      const roughness = stored("roughness") ? clamp(objectNumber(object, "roughness"), 0, 1) : (part.roughness ?? clamp(objectNumber(object, "roughness"), 0, 1));
      const own = stored("emissionColor") ? linear(colorOf(stored("emissionColor"))) : color;
      const glow: Vec3 = [own[0] * strength, own[1] * strength, own[2] * strength];
      const opacity = clamp(objectNumber(object, "opacity"), 0, 1);
      const transmission = clamp(objectNumber(object, "transmission"), 0, 1);
      const inverse = invert(model);
      if (opacity <= 0) continue;
      if (!inverse || !isFiniteMatrix(model) || !isFiniteMatrix(inverse)) continue;
      const u: ObjectUniforms = {
        model,
        normal: transpose(inverse),
        color: [color[0], color[1], color[2], 1],
        material: [metalness, roughness, opacity, transmission],
        emission: [glow[0], glow[1], glow[2], 0],
        surface: [clamp(objectNumber(object, "ior"), 1, 3), clamp(objectNumber(object, "softness"), 0, 1), 0, 0],
        volume: [0, 0, 0, 0],
        maps: [part.normalMap === null ? 0 : 1, part.armMap === null ? 0 : 1, clamp(objectNumber(object, "textureScale"), 0.001, 1000), fromMap],
      };
      if (stored("color") && !textured) part.picture = null;
      if (object.shape === "particles") {
        const partInverse = invert(part.transform);
        const partNormal = partInverse ? transpose(partInverse) : null;
        if (count > 0 && partNormal && isFiniteMatrix(part.transform) && isFiniteMatrix(partNormal)) {
          emitters.push({ part, uniforms: u, particles: particleUniforms(object, part.transform, partNormal), count, cloud: false });
        }
      } else if (object.shape === "cloud") {
        const drift = objectNumber(object, "drift");
        u.surface[2] = whole(objectNumber(object, "seed")) & 0xffff;
        u.volume = [
          clamp(objectNumber(object, "density"), 0, 100), clamp(objectNumber(object, "coverage"), 0, 1), clamp(objectNumber(object, "fluffiness"), 0, 1),
          Math.fround(Number.isFinite(drift) ? drift % 10_000 : 0),
        ];
        u.surface[1] = Math.max(u.surface[1]!, 1);
        clouds.push({ part, uniforms: u, particles: null, count: 1, cloud: true });
      } else {
        draws.push({ part, uniforms: u, particles: null, count: 1, cloud: false });
      }
    }
    const last = draws[draws.length - 1];
    if (strength > 0 && draws.length > drawnBefore && last && last.uniforms.emission.some((v) => v !== 0)) {
      const size = Math.max(...objectSize(object)) * 0.5;
      glows.push({ place: [place[12]!, place[13]!, place[14]!], size: Math.max(size, 0.01), light: [last.uniforms.emission[0]!, last.uniforms.emission[1]!, last.uniforms.emission[2]!] });
    }
  }
  // The brightest glows first, as many as the shader takes.
  const kept = glows.slice().sort((a, b) => Math.max(...b.light) * b.size - Math.max(...a.light) * a.size).slice(0, 4);
  kept.forEach((g, i) => {
    uniforms.glowPlace.splice(i * 4, 4, g.place[0], g.place[1], g.place[2], g.size);
    uniforms.glowColor.splice(i * 4, 4, g.light[0], g.light[1], g.light[2], 0);
  });
  uniforms.settings[2] = kept.length;

  const eye = uniforms.camera;
  const far = (item: Item): number => {
    const m = item.uniforms.model;
    return (eye[0]! - m[12]!) ** 2 + (eye[1]! - m[13]!) ** 2 + (eye[2]! - m[14]!) ** 2;
  };
  const items = [...draws, ...emitters, ...clouds];
  // Stable sorts, as Swift's are.
  const solid = items.filter((i) => isSolid(i.uniforms)).sort((a, b) => far(a) - far(b));
  const clear = items.filter((i) => !isSolid(i.uniforms)).sort((a, b) => far(b) - far(a));
  return {
    scene: uniforms,
    backdrop: boolOf(sceneValue(scene, "backdrop")),
    bloom: clamp(sceneNumber(scene, "bloom"), 0, 10),
    solid,
    clear,
    clouds: clouds.length > 0,
  };
}
