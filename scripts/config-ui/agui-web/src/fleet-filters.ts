import { NO_FILTERS, type Filters } from "./fleet-model";

export type ViewFilters = Filters & { finished: boolean };
export const EMPTY_FILTERS: ViewFilters = { ...NO_FILTERS, finished: false };
export const FILTER_KEY = "fleet-filters";
const strings = (x: unknown) => (Array.isArray(x) ? x.filter((s): s is string => typeof s === "string") : []);
export function readFilters(): ViewFilters {
  try {
    const v = JSON.parse(localStorage.getItem(FILTER_KEY) ?? "null");
    if (v && typeof v === "object") return { lanes: strings(v.lanes).filter((l) => l !== "claudex" && l !== "cloud"), states: strings(v.states), text: typeof v.text === "string" ? v.text : "", finished: v.finished === true };
  } catch { }
  return EMPTY_FILTERS;
}
