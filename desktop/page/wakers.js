// Who can be told how to wake a computer: only wakers keep network addresses; paired computers know those of their own list.
export const wakersFor = (id, computers) => (computers.find((one) => one.id === id)?.canWake ? computers.filter((one) => one.system === "waker" && one.id !== id) : []);
