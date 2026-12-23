// Dictionaries read by names a document chooses (asset names, symbol names, model names).
// A plain object answers names it does not hold from Object.prototype ("constructor",
// "__proto__", "toString"…), so every such lookup asks for the object's own entries only.

/** `record[key]` when the record has that key itself, else undefined. */
export function own<T>(record: Readonly<Record<string, T>> | null | undefined, key: string): T | undefined {
  if (record === null || record === undefined || typeof record !== "object") return undefined;
  return Object.prototype.hasOwnProperty.call(record, key) ? record[key] : undefined;
}

/** A record's own entries as a Map, which has no inherited names to answer with. */
export function ownMap<T>(record: Readonly<Record<string, T>> | null | undefined): Map<string, T> {
  const map = new Map<string, T>();
  if (record === null || record === undefined || typeof record !== "object") return map;
  for (const key of Object.keys(record)) map.set(key, record[key]!);
  return map;
}
