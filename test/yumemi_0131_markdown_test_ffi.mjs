// Timing (ms) for parsing and rendering pathological Markdown inputs.
export function timed(run) {
  const start = performance.now();
  const value = run();
  return [value, performance.now() - start];
}
