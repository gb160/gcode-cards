import type { ModuleHost } from '@prusa/connect-ui/slots';

/**
 * The printer a card talks to: the one picked in its settings, or the only
 * printer there is when none was picked. Empty when it cannot tell.
 */
export const printerIdOf = (
  host: ModuleHost,
  config: Readonly<Record<string, unknown>>,
): string => {
  const chosen = config['printer'];
  if (typeof chosen === 'string' && chosen !== '') return chosen;
  const only = host.fleet.devices.length === 1 ? host.fleet.devices[0] : undefined;
  return only?.id ?? '';
};
