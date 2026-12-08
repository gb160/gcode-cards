<!--
  A dashboard card with one printer's status in large type: percent complete
  and time left first, then the heaters and the rest of the readings.

  Nothing here may look current when it is not. The card reads the printer's
  whole state every two seconds, and listens to the live temperature stream
  between those reads. Every read and every frame stamps the card; when the
  stamps stop, the numbers dim and the card says how long it has been quiet.
-->
<script lang="ts">
  import { Badge, TilePanel } from '@prusa/connect-ui/primitives';
  import type { CardProps } from '@prusa/connect-ui/slots';
  import { onDestroy, onMount } from 'svelte';

  import { heldHost } from '../host';
  import { printerIdOf } from './printer';

  let { config, title }: CardProps = $props();

  const host = heldHost();
  const t = host.t;

  type Device = Awaited<ReturnType<typeof host.client.getDevice>>;

  const POLL_MS = 2000;
  /** Quiet this long and the numbers are marked as old. */
  const QUIET_S = 8;
  /** Quiet this long and the freshness line says how old, still without alarm. */
  const NOTICE_S = 4;
  const TELEMETRY = 'com.prusa.connect.device.telemetry.sampled' as const;
  const TOOL_NUMBERS = [1, 2, 3, 4, 5, 6, 7, 8];
  const RING = 62;
  const CIRCLE = 2 * Math.PI * RING;

  const printerId = $derived(printerIdOf(host, config));
  const showTools = $derived(config['tools'] !== false);
  // Each stat tile can be switched off in the card's settings; all on by default.
  const shows = (key: string): boolean => config[key] !== false;
  const anyStat = $derived(
    ['nozzle', 'bed', 'chamber', 'z', 'speed', 'flow', 'chamber-fan'].some((k) => config[k] !== false),
  );

  let snapshot: Device | undefined = $state();
  // Readings from the stream that are newer than the snapshot.
  let live: Record<string, number | string | boolean> = $state({});
  let readAt = $state(0);
  let frameAt = $state(0);
  let now = $state(Date.now());
  let failed = $state(false);

  const updatedAt = $derived(Math.max(readAt, frameAt));
  const age = $derived(
    updatedAt === 0 ? 0 : Math.max(0, Math.floor((now - updatedAt) / 1000)),
  );
  const connecting = $derived(updatedAt === 0 && !failed);
  const quiet = $derived(updatedAt !== 0 && age > QUIET_S);
  const offline = $derived(snapshot !== undefined && !snapshot.connected);
  const old = $derived(quiet || offline || failed);

  const value = (path: string): unknown =>
    live[path] ?? snapshot?.state[path];

  const reading = (path: string): number | undefined => {
    const v = value(path);
    return typeof v === 'number' && Number.isFinite(v) && v >= 0 ? v : undefined;
  };

  const toolId = (number: number): string =>
    snapshot?.tools?.gcode_tool_map?.[String(number - 1)] ?? String(number - 1);
  const toolKey = (number: number, leaf: string): string =>
    `/tools/${toolId(number)}/${leaf}`;
  const materialOf = (number: number): string => {
    const v = value(
      `/tools/${toolId(number)}/material_package_instance/package/material/abbreviation`,
    );
    return typeof v === 'string' ? v : '';
  };

  // The tools this printer reports. One with no tool tree has just the one.
  const tools = $derived(
    TOOL_NUMBERS.filter(
      (n) =>
        value(toolKey(n, 'nozzle_temp')) !== undefined &&
        value(toolKey(n, 'enabled')) !== false,
    ),
  );
  const activeTool = $derived(tools.find((n) => value(toolKey(n, 'active')) === true));
  // The tool shown in the nozzle box: the one in use, or when none is picked
  // the hottest, so a nozzle that is still cooling is not hidden.
  const shownTool = $derived(
    activeTool ??
      [...tools].sort(
        (a, b) =>
          (reading(toolKey(b, 'nozzle_temp')) ?? -1) -
          (reading(toolKey(a, 'nozzle_temp')) ?? -1),
      )[0],
  );

  const stateWord = $derived(
    typeof value('/state') === 'string' ? String(value('/state')).toUpperCase() : '',
  );
  const printing = $derived(
    snapshot?.job?.running === true ||
      stateWord === 'PRINTING' ||
      stateWord === 'PAUSED',
  );
  const progress = $derived(
    typeof snapshot?.job?.progress === 'number'
      ? Math.max(0, Math.min(100, Math.round(snapshot.job.progress)))
      : undefined,
  );
  const remaining = $derived(
    printing &&
      typeof snapshot?.job?.time_remaining_ms === 'number' &&
      snapshot.job.time_remaining_ms > 0
      ? Math.round(snapshot.job.time_remaining_ms / 1000)
      : undefined,
  );
  const jobName = $derived(
    snapshot?.job?.display_name === '' ? undefined : snapshot?.job?.display_name,
  );

  // The badge a state wears, the same as the stock printer card draws it.
  const BADGE = {
    PRINTING: 'stateActive',
    BUSY: 'stateBusy',
    MANIPULATING: 'stateMoving',
    READY: 'stateReady',
    FINISHED: 'stateFinished',
    STOPPED: 'stateStopped',
    PAUSED: 'statePaused',
    ATTENTION: 'stateAttention',
    ERROR: 'stateFault',
    IDLE: 'stateIdle',
  } as const;
  const badge = $derived(
    offline
      ? ('stateOffline' as const)
      : (BADGE[stateWord as keyof typeof BADGE] ?? ('stateQuiet' as const)),
  );

  // A tool's filament colour comes from the printer first: it reports the
  // material's primary colour as #rrggbb or #rrggbbaa. Where it reports none,
  // the colour picked on Connect's own printer page is used; Connect keeps
  // that one in this browser.
  const REPORTED_COLOR = 'material_package_instance/package/material/primary_color/color_rgba';
  const HEX = /^#[0-9a-f]{6}([0-9a-f]{2})?$/i;
  const COLORS: Record<string, string> = {
    red: '#BD013C', brown: '#703C31', purple: '#6C328C', cyan: '#007BBF',
    blue: '#014598', teal: '#00766E', darkGreen: '#006940', green: '#70C140',
    beige: '#B5A37B', yellow: '#FFF968', amber: '#FEA000', orange: '#FA6418',
    gray: '#808080', darkGray: '#4B4B4B', black: '#000000', white: '#FFFFFF',
    lightGray: '#E1E1E1', silver: '#A0A0A0',
  };
  let swatches: Record<number, string> = $state({});
  $effect(() => {
    void readAt;
    void frameAt;
    const id = printerId;
    const next: Record<number, string> = {};
    for (const n of TOOL_NUMBERS) {
      const reported = value(toolKey(n, REPORTED_COLOR));
      if (typeof reported === 'string' && HEX.test(reported)) {
        next[n] = reported;
        continue;
      }
      try {
        const name = globalThis.localStorage?.getItem(
          `prusa.prusa-connect.filament-color:${JSON.stringify([id, toolId(n)])}`,
        );
        const hex = name === null || name === undefined ? undefined : COLORS[name];
        if (hex !== undefined) next[n] = hex;
      } catch {
        // No storage in this browser: no colours.
      }
    }
    swatches = next;
  });
  const stateText = $derived(offline ? 'OFFLINE' : stateWord === '' ? '—' : stateWord);

  const duration = (seconds: number): string => {
    const d = Math.floor(seconds / 86400);
    const h = Math.floor((seconds % 86400) / 3600);
    const m = Math.floor((seconds % 3600) / 60);
    if (d > 0) return t('gcode-cards.status.dur-dh', { d, h });
    if (h > 0) return t('gcode-cards.status.dur-hm', { h, m });
    if (m > 0) return t('gcode-cards.status.dur-m', { m });
    return t('gcode-cards.status.dur-s', { s: Math.max(1, seconds) });
  };
  const endsAt = $derived(
    remaining === undefined
      ? ''
      : new Date(now + remaining * 1000).toLocaleTimeString([], {
          hour: '2-digit',
          minute: '2-digit',
        }),
  );

  const deg = (v: number | undefined): string => (v === undefined ? '—' : `${Math.round(v)}°`);
  const target = (path: string): string => {
    const v = reading(path);
    return v === undefined || v === 0 ? t('gcode-cards.status.off') : `${Math.round(v)}°`;
  };
  const nozzlePath = $derived(shownTool === undefined ? '' : toolKey(shownTool, 'nozzle_temp'));
  const nozzleGoal = $derived(shownTool === undefined ? '' : toolKey(shownTool, 'nozzle_target_temp'));
  const hasChamber = $derived(reading('/temperature/chamber') !== undefined);
  const chamberFan = $derived.by(() => {
    const v = value('/chamber/fan_pwm_target');
    if (typeof v !== 'number') return undefined;
    return v < 0 ? t('gcode-cards.status.auto') : `${Math.round(v)}%`;
  });
  const percent = (path: string): string => {
    const v = reading(path);
    return v === undefined ? '—' : `${Math.round(v)}%`;
  };

  // The whole state, every two seconds while the page is in view.
  $effect(() => {
    const id = printerId;
    if (id === '') return;
    snapshot = undefined;
    live = {};
    readAt = 0;
    frameAt = 0;
    failed = false;
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const read = async (): Promise<void> => {
      clearTimeout(timer);
      if (!document.hidden) {
        try {
          const device = await host.client.getDevice(
            { path: { device_id: id } },
            host.signal,
          );
          if (stopped) return;
          snapshot = device;
          live = {};
          readAt = Date.now();
          failed = false;
        } catch {
          if (!stopped && !host.signal.aborted) failed = true;
        }
      }
      if (!stopped) timer = setTimeout(() => void read(), POLL_MS);
    };
    const visible = (): void => {
      if (!document.hidden) void read();
    };
    document.addEventListener('visibilitychange', visible);
    void read();
    return () => {
      stopped = true;
      clearTimeout(timer);
      document.removeEventListener('visibilitychange', visible);
    };
  });

  // Readings between those reads. This is best effort: the two-second read
  // above carries the card on its own if the stream is refused or drops.
  $effect(() => {
    const id = printerId;
    if (id === '') return;
    let stopped = false;
    let subscription: { close(): void } | undefined;
    const listen = async (): Promise<void> => {
      while (!stopped && !host.signal.aborted) {
        try {
          const stream = host.client.events({
            types: [TELEMETRY],
            origins: [`device:${id}`],
          });
          subscription = stream;
          for await (const event of stream) {
            if (stopped) break;
            const body = event.payload;
            if (typeof body !== 'object' || body === null) continue;
            const { path, value: sample } = body as { path?: unknown; value?: unknown };
            if (typeof path !== 'string' || path === '') continue;
            if (
              typeof sample === 'number' ||
              typeof sample === 'string' ||
              typeof sample === 'boolean'
            ) {
              live[path] = sample;
              frameAt = Date.now();
            }
          }
        } catch {
          // Try again below.
        }
        if (!stopped) await new Promise((resolve) => setTimeout(resolve, 3000));
      }
    };
    void listen();
    return () => {
      stopped = true;
      subscription?.close();
    };
  });

  let clock: ReturnType<typeof setInterval> | undefined;
  onMount(() => {
    clock = setInterval(() => (now = Date.now()), 1000);
  });
  onDestroy(() => clearInterval(clock));
</script>

<TilePanel title={title.trim() === '' ? t('gcode-cards.status.heading') : title}>
  {#if printerId === ''}
    <p class="text-sm text-muted-foreground">{t('gcode-cards.no-printer')}</p>
  {:else if snapshot === undefined}
    <p class="text-sm text-muted-foreground" role="status">
      {failed ? t('gcode-cards.status.unreachable') : t('gcode-cards.status.connecting')}
    </p>
  {:else}
    <div class="@container/status flex min-h-0 flex-1 flex-col gap-3.5 overflow-y-auto pt-1">
      <div class="flex items-center justify-between gap-2">
        <span class="min-w-0 truncate text-lg font-bold">{snapshot.name}</span>
        <Badge size="md" variant={badge} class="shrink-0">{stateText}</Badge>
      </div>

      <div class="flex items-center justify-between gap-2 text-xs">
        <span class="min-w-0 truncate font-mono text-muted-foreground" title={jobName ?? ''}>
          {jobName === undefined
            ? t('gcode-cards.status.nojob')
            : printing
              ? jobName
              : t('gcode-cards.status.last', { name: jobName })}
        </span>
        <span
          class={`flex shrink-0 items-center gap-1.5 tabular-nums ${old ? 'text-[#fbbf24]' : 'text-muted-foreground'}`}
          role="status"
        >
          <span class={`size-2 rounded-full ${old ? 'bg-[#fbbf24]' : connecting ? 'bg-muted-foreground' : 'bg-[#4ade80]'}`}></span>
          {#if connecting}
            {t('gcode-cards.status.connecting')}
          {:else if quiet || failed}
            {t('gcode-cards.status.nodata', { n: age })}
          {:else if age >= NOTICE_S}
            {t('gcode-cards.status.updated', { n: age })}
          {:else}
            {t('gcode-cards.status.live')}
          {/if}
        </span>
      </div>

      {#if offline || quiet || failed}
        <p class="rounded-md border border-[#f59e0b66] bg-[#f59e0b1a] px-2.5 py-1.5 text-sm text-[#fcd34d]" role="alert">
          {offline
            ? t('gcode-cards.status.offline-note')
            : t('gcode-cards.status.stale-note')}
        </p>
      {/if}

      <div class={`flex flex-col items-center gap-4 @md/status:flex-row @md/status:items-center ${old ? 'opacity-45' : ''}`}>
        <div class="relative size-[9.5rem] shrink-0">
          <svg viewBox="0 0 150 150" class="size-full -rotate-90" aria-hidden="true">
            <circle cx="75" cy="75" r={RING} fill="none" class="stroke-foreground/15" stroke-width="12" />
            {#if printing && progress !== undefined}
              <circle
                cx="75"
                cy="75"
                r={RING}
                fill="none"
                class="stroke-primary transition-[stroke-dashoffset] duration-500"
                stroke-width="12"
                stroke-linecap="round"
                stroke-dasharray={CIRCLE}
                stroke-dashoffset={CIRCLE * (1 - progress / 100)}
              />
            {/if}
          </svg>
          <div class="absolute inset-0 grid grid-rows-[1fr_auto_1fr] justify-items-center">
            <span></span>
            <span class="text-4xl font-extrabold tabular-nums leading-none">
              {printing && progress !== undefined ? `${progress}%` : t('gcode-cards.status.idle')}
            </span>
            <span class="mt-1.5 self-start text-xs font-semibold uppercase tracking-wide text-muted-foreground">
              {printing ? t('gcode-cards.status.complete') : t('gcode-cards.status.ready')}
            </span>
          </div>
        </div>
        <!-- The big number sits in the middle row of a box as tall as the ring,
             so it shares the ring number's centre line. -->
        <div class="grid min-w-0 grid-rows-[auto_auto_auto] justify-items-center text-center @md/status:h-[9.5rem] @md/status:grid-rows-[1fr_auto_1fr] @md/status:justify-items-start @md/status:text-left">
          <span class="mb-1.5 self-end text-xs font-semibold uppercase tracking-wide text-muted-foreground">
            {t('gcode-cards.status.timeleft')}
          </span>
          <span class="text-4xl font-extrabold tabular-nums leading-none whitespace-nowrap">
            {remaining === undefined ? '—' : duration(remaining)}
          </span>
          <span class="mt-1.5 self-start text-sm text-muted-foreground">
            {remaining === undefined
              ? t('gcode-cards.status.nojob')
              : t('gcode-cards.status.endsat', { time: endsAt })}
          </span>
        </div>
      </div>

      {#if anyStat}
      <div class={`grid grid-cols-2 gap-2 @md/status:grid-cols-3 ${old ? 'opacity-45' : ''}`}>
        {#if shows('nozzle')}
        <div class="rounded-lg border border-input bg-secondary px-2.5 py-2">
          <div class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
            {shownTool === undefined
              ? t('gcode-cards.status.nozzle')
              : t('gcode-cards.status.nozzle-tool', { tool: shownTool })}
          </div>
          <div class="mt-1 text-2xl font-bold tabular-nums">
            {deg(reading(nozzlePath))}<span class="text-sm font-medium text-muted-foreground"> / {target(nozzleGoal)}</span>
          </div>
        </div>
        {/if}
        {#if shows('bed')}
        <div class="rounded-lg border border-input bg-secondary px-2.5 py-2">
          <div class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">{t('gcode-cards.status.bed')}</div>
          <div class="mt-1 text-2xl font-bold tabular-nums">
            {deg(reading('/temperature/bed'))}<span class="text-sm font-medium text-muted-foreground"> / {target('/temperature/bed_target')}</span>
          </div>
        </div>
        {/if}
        {#if hasChamber && shows('chamber')}
          <div class="rounded-lg border border-input bg-secondary px-2.5 py-2">
            <div class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">{t('gcode-cards.status.chamber')}</div>
            <div class="mt-1 text-2xl font-bold tabular-nums">
              {deg(reading('/temperature/chamber'))}<span class="text-sm font-medium text-muted-foreground"> / {target('/temperature/chamber_target')}</span>
            </div>
          </div>
        {/if}
        {#if shows('z')}
        <div class="rounded-lg border border-input bg-secondary px-2.5 py-2">
          <div class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">{t('gcode-cards.status.z')}</div>
          <div class="mt-1 text-2xl font-bold tabular-nums">
            {reading('/axis/z') === undefined ? '—' : (reading('/axis/z') ?? 0).toFixed(1)}<span class="text-sm font-medium text-muted-foreground"> mm</span>
          </div>
        </div>
        {/if}
        {#if shows('speed')}
        <div class="rounded-lg border border-input bg-secondary px-2.5 py-2">
          <div class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">{t('gcode-cards.status.speed')}</div>
          <div class="mt-1 text-2xl font-bold tabular-nums">{percent('/speed')}</div>
        </div>
        {/if}
        {#if shows('flow')}
        <div class="rounded-lg border border-input bg-secondary px-2.5 py-2">
          <div class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">{t('gcode-cards.status.flow')}</div>
          <div class="mt-1 text-2xl font-bold tabular-nums">{percent('/flow')}</div>
        </div>
        {/if}
        {#if chamberFan !== undefined && shows('chamber-fan')}
          <div class="rounded-lg border border-input bg-secondary px-2.5 py-2">
            <div class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">{t('gcode-cards.status.chamber-fan')}</div>
            <div class="mt-1 text-2xl font-bold tabular-nums">{chamberFan}</div>
          </div>
        {/if}
      </div>
      {/if}

      {#if showTools && tools.length > 1}
        <div class={`grid grid-cols-4 gap-1.5 @md/status:grid-cols-8 ${old ? 'opacity-45' : ''}`}>
          {#each tools as tool (tool)}
            <div
              class={`rounded-md border px-1 py-1.5 text-center text-xs ${activeTool === tool ? 'border-primary font-bold text-foreground' : 'border-input text-muted-foreground'}`}
              title={deg(reading(toolKey(tool, 'nozzle_temp')))}
            >
              T{tool}{materialOf(tool) === '' ? '' : ` ${materialOf(tool)}`}
              <span
                class="mx-1 mt-1 block h-1.5 rounded-full ring-1 ring-foreground/20"
                style={`background:${swatches[tool] ?? 'transparent'}`}
              ></span>
            </div>
          {/each}
        </div>
      {/if}
    </div>
  {/if}
</TilePanel>
