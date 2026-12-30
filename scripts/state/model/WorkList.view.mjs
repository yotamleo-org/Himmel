export const title = 'A row on the list of work';
const FREE = 'Taken, time run out';
export const state = ({ row, clock }) => ({
  none: 'Not on the list', open: 'Open', claimed: row.until > clock ? 'Taken' : FREE, answered: 'Answered', delivered: 'Delivered',
})[row.state];
export const group = ({ row, clock }) => ({ none: 'gone', open: 'free', claimed: row.until > clock ? 'taken' : 'free', answered: 'done', delivered: 'gone' })[row.state];
export const colors = { free: 'yellow', taken: 'blue', done: 'teal', gone: 'tan' };
export const step = (action, from) => {
  const who = state(from) === 'Taken' ? 'the holder' : 'anybody';
  return { Open: 'somebody asks', Claim: `${who} takes it`, Release: `${who} gives it back`, Answer: `${who} answers`,
    Miss: 'the delivery fails', Deliver: 'the answer arrives', Read: 'somebody reads it', Tick: 'the time runs out' }[action];
};
