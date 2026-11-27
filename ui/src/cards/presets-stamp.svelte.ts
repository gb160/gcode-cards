// A counter the editor bumps after every write, so the Macros card reloads.
export const presetsStamp = $state({ value: 0 });

export const bumpPresets = (): void => {
  presetsStamp.value += 1;
};
