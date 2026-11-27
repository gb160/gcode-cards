// A shortcut's summary can start with bracketed tags that the cards read:
//   [Heating]        the section its button sits under
//   [live]           allowed while a print is in progress
// as in "[Heating][live] Set the nozzle temperature". Anything after the tags
// is the summary text. Connect stores a summary as plain text, so these tags
// are how the cards keep more than the text there.

const GROUP = /^\s*\[([^\]]+)\]\s*/;

export type Tags = { section: string; live: boolean; text: string };

export const parseSummary = (summary: string): Tags => {
  let rest = summary;
  let section = '';
  let live = false;
  for (;;) {
    const found = GROUP.exec(rest);
    if (found === null) break;
    const label = (found[1] ?? '').trim();
    if (label.toLowerCase() === 'live') {
      live = true;
    } else if (section === '') {
      section = label;
    } else {
      break; // a second section tag is just text
    }
    rest = rest.slice(found[0].length);
  }
  return { section, live, text: rest };
};

export const composeSummary = ({ section, live, text }: Tags): string => {
  const head = (section === '' ? '' : `[${section}]`) + (live ? '[live]' : '');
  if (head === '') return text;
  return text === '' ? head : `${head} ${text}`;
};
