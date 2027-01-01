import { List$Empty, List$NonEmpty, List$NonEmpty$first, List$NonEmpty$rest, List$isNonEmpty } from "../../gleam.mjs";

export function listOf(items) {
  let list = List$Empty();
  for (let i = items.length - 1; i >= 0; i--) list = List$NonEmpty(items[i], list);
  return list;
}

export function arrayOf(value) {
  if (Array.isArray(value)) return value;
  const out = [];
  for (let cur = value; List$isNonEmpty(cur); cur = List$NonEmpty$rest(cur)) out.push(List$NonEmpty$first(cur));
  return out;
}
