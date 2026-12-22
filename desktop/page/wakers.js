// Who can be told how to wake a computer: only wakers keep network addresses; paired computers know those of their own list.
export const wakersFor = (id, computers) => (computers.find((one) => one.id === id)?.canWake ? computers.filter((one) => one.system === "waker" && one.id !== id) : []);
// What to ask after somebody was paired: { computers, wakers }, or null. The answer goes to every waker, so the question has to name all of them.
// A new waker is asked about for all computers that can be woken; one that was only paired again knows them already.
export function askAfter(id, computers, again) {
  const one = computers.find((other) => other.id === id);
  if (!one || (one.system === "waker" && again)) return null;
  const about = one.system === "waker" ? computers.filter((other) => wakersFor(other.id, computers).length) : [one], wakers = wakersFor(about[0]?.id, computers);
  return wakers.length ? { computers: about, wakers } : null;
}
