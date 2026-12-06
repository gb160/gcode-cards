// A shortcut's summary can start with bracketed tags that the cards read:
//   [Heating]        the section its button sits under
//   [live]           allowed while a print is in progress
//   [#3]             its place among the buttons of its section (1 is first)
// as in "[Heating][#2][live] Set the nozzle temperature". Anything after the
// tags is the summary text. Connect stores a summary as plain text, so these
// tags are how the cards keep more than the text there.

const GROUP = /^\s*\[([^\]]+)\]\s*/;
const PLACE = /^#(\d{1,4})$/;

export type Tags = {
  section: string;
  live: boolean;
  /** Place within its section, or undefined when it has never been placed. */
  order: number | undefined;
  text: string;
};

export const parseSummary = (summary: string): Tags => {
  let rest = summary;
  let section = '';
  let live = false;
  let order: number | undefined;
  for (;;) {
    const found = GROUP.exec(rest);
    if (found === null) break;
    const label = (found[1] ?? '').trim();
    const place = PLACE.exec(label);
    if (label.toLowerCase() === 'live') {
      live = true;
    } else if (place !== null && order === undefined) {
      order = Number(place[1]);
    } else if (section === '') {
      section = label;
    } else {
      break; // a second section tag is just text
    }
    rest = rest.slice(found[0].length);
  }
  return { section, live, order, text: rest };
};

export const composeSummary = ({ section, live, order, text }: Tags): string => {
  const head =
    (section === '' ? '' : `[${section}]`) +
    (order === undefined ? '' : `[#${order}]`) +
    (live ? '[live]' : '');
  if (head === '') return text;
  return text === '' ? head : `${head} ${text}`;
};
