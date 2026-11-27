<!--
  A dashboard card with one line of G-code: type it, send it, and see whether
  the printer accepted it. Up and down recall what was sent before.
-->
<script lang="ts">
  import { describeFault } from '@prusa/connect-ui/i18n';
  import {
    Button,
    FaultAlert,
    Input,
    TilePanel,
  } from '@prusa/connect-ui/primitives';
  import type { CardProps } from '@prusa/connect-ui/slots';

  import { heldHost } from '../host';
  import { printerIdOf } from './printer';

  let { config, title }: CardProps = $props();

  const host = heldHost();
  const t = host.t;

  type Entry = { at: string; gcode: string; status: string; note: string };

  let line = $state('');
  let pending = $state(false);
  let thrown: unknown = $state(undefined);
  let history: Entry[] = $state([]);
  // What was sent, newest first, and where up and down are in it.
  const sent: string[] = [];
  let recall = -1;

  const printerId = $derived(printerIdOf(host, config));

  const stamp = (): string =>
    new Date().toLocaleTimeString([], {
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
    });

  const remember = (entry: Entry): void => {
    history = [entry, ...history].slice(0, 6);
  };

  async function send(): Promise<void> {
    const gcode = line.trim();
    if (gcode === '' || pending || printerId === '') return;
    pending = true;
    thrown = undefined;
    try {
      const out = await host.client.sendPrinterGcode(
        { path: { device_id: printerId }, body: { lines: [gcode] } },
        host.signal,
      );
      const step = out.steps?.[0];
      remember({
        at: stamp(),
        gcode,
        status: step?.status ?? 'refused',
        note: step?.detail ?? step?.machine_reason ?? step?.answer ?? '',
      });
      sent.unshift(gcode);
      recall = -1;
      line = '';
    } catch (error) {
      if (!host.signal.aborted) thrown = error;
    } finally {
      pending = false;
    }
  }

  function onkeydown(event: KeyboardEvent): void {
    if (event.key === 'Enter') {
      event.preventDefault();
      void send();
    } else if (event.key === 'ArrowUp' && sent.length > 0) {
      event.preventDefault();
      recall = Math.min(recall + 1, sent.length - 1);
      line = sent[recall] ?? '';
    } else if (event.key === 'ArrowDown' && recall >= 0) {
      event.preventDefault();
      recall -= 1;
      line = recall >= 0 ? (sent[recall] ?? '') : '';
    }
  }
</script>

<TilePanel
  title={title.trim() === '' ? t('gcode-cards.gcode.heading') : title}
>
  {#if printerId === ''}
    <p class="text-sm text-muted-foreground">{t('gcode-cards.no-printer')}</p>
  {:else}
    <div class="min-h-0 flex-1 overflow-y-auto pb-1">
    <div class="flex gap-2">
      <Input
        value={line}
        oninput={(event) => (line = event.currentTarget.value)}
        {onkeydown}
        class="font-mono"
        placeholder={t('gcode-cards.gcode.placeholder')}
        aria-label={t('gcode-cards.gcode.label')}
        autocomplete="off"
        autocapitalize="characters"
        spellcheck={false}
      />
      <Button {pending} onclick={() => void send()}>
        {t('gcode-cards.gcode.send')}
      </Button>
    </div>

    {#if thrown !== undefined}
      <FaultAlert fault={describeFault(thrown)} />
    {/if}

    {#if history.length === 0}
      <p class="mt-3 text-xs text-muted-foreground">
        {t('gcode-cards.gcode.nothing')}
      </p>
    {:else}
      <ul class="mt-3 flex flex-col gap-1 font-mono text-xs">
        {#each history as entry, index (index)}
          <li class="flex flex-wrap gap-x-2">
            <span class="text-muted-foreground">{entry.at}</span>
            <span>{entry.gcode}</span>
            <span
              class={entry.status === 'accepted'
                ? 'text-muted-foreground'
                : 'font-semibold'}
            >
              {entry.status === 'accepted' ? '✓ ' : '✗ '}{t(
                `gcode-cards.status.${entry.status}`,
              )}
            </span>
            {#if entry.note !== ''}
              <span class="text-muted-foreground">{entry.note}</span>
            {/if}
          </li>
        {/each}
      </ul>
    {/if}
    <p class="mt-3 text-xs text-muted-foreground">
      {t('gcode-cards.gcode.hint')}
    </p>
    </div>
  {/if}
</TilePanel>
