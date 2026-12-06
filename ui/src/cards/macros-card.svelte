<!--
  A dashboard card with one tile for each stored G-code preset. Every tile is
  the same small size. A tile runs on one press, with no confirm step; one that
  needs a tool, a number or a percent shows a down arrow after its name, and
  pressing it opens its picker. Choosing from the last list in the picker runs
  it; typing a number runs it on Enter. Arrow keys on a closed list only change
  the choice, and Enter then runs it.

  Tiles can be put in order with the Reorder switch: drag a tile by its handle,
  or focus the handle and use the arrow keys. The order is kept in each
  preset's summary as a [#n] tag, so it is the same on every device.

  A preset whose steps use {tool}, {temp} or {cool} is a template. It gets a
  Tool 1 to 8 picker (with the filament set in each tool), and the card fills
  the placeholders in and sends the finished lines itself, one request per
  line, so no single request has to outlast a long heating or cooling wait:
    {tool}  the picked tool minus one, because the printer counts from T0
    {temp}  the maximum print temperature of the filament set in that tool
    {cool}  {temp} minus 20
-->
<script lang="ts">
  import { describeFault } from '@prusa/connect-ui/i18n';
  import {
    Button,
    FaultAlert,
    Skeleton,
    TilePanel,
  } from '@prusa/connect-ui/primitives';
  import type { CardProps } from '@prusa/connect-ui/slots';

  import { heldHost } from '../host';
  import EditorPanel from './editor-panel.svelte';
  import { bumpPresets, presetsStamp } from './presets-stamp.svelte';
  import { printerIdOf } from './printer';
  import { composeSummary, parseSummary } from './summary-tags';

  let { config, title }: CardProps = $props();

  const host = heldHost();
  const t = host.t;

  // section is the [Tag] a summary starts with, or empty when it has none.
  type Preset = {
    name: string;
    summary: string;
    section: string;
    live: boolean;
    order: number | undefined;
    steps: string[];
  };
  type Section = { key: string; heading: string; items: Preset[] };
  type Plan = { lines: string[]; details: string };
  type Step = {
    status: string;
    gcode: string;
    detail?: string;
    code?: string;
    machine_reason?: string;
  };
  // running is how many lines the printer has accepted so far, and so the one
  // it is executing now; line is that line. Zero means none has been accepted yet.
  type Progress = { running: number; total: number; line: string; waiting: boolean };

  // Lines that cannot start anything moving or heating.
  // {tool} {temp} {cool} {percent} {number:MIN-MAX}
  const PLACEHOLDER = /\{(tool|temp|cool|percent)\}|\{number:\d{1,4}-\d{1,4}\}/;
  const NUMBER = /\{number:(\d{1,4})-(\d{1,4})\}/;
  const NUMBER_ALL = /\{number:\d{1,4}-\d{1,4}\}/g;
  const TOOLS = [1, 2, 3, 4, 5, 6, 7, 8];
  const PERCENTS = [0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100];
  // A person thinks of a fan or a light in percent; the printer takes 0 to 255.
  const percentToByte = (percent: number): number =>
    Math.round((percent * 255) / 100);
  // Which of the material's temperatures a template's {temp} takes.
  const TEMP_KEY = 'max_print_temperature';
  // A filament temperature outside this is read as bad data, not obeyed.
  const TEMP_LOW = 150;
  const TEMP_HIGH = 300;
  const COOL_BELOW = 20;
  // A line the printer turned away because it was still busy is sent again,
  // this many times, this far apart. Any other refusal ends the run.
  const BUSY_RETRIES = 30;
  const BUSY_PAUSE_MS = 4000;
  const BUSY_WORDING = /did not accept/i;
  // A summary that starts [Heating] puts its preset under a Heating heading.
  // A leading number, as in [1 Heating], orders the headings and is not shown.
  const NUMBERING = /^\d+[\s.:)-]+/;
  // A print is in progress in either of these states.
  const IN_PROGRESS = new Set(['PRINTING', 'PAUSED']);
  const POLL_MS = 5000;

  let presets: Preset[] = $state([]);
  let materials: Record<number, string> = $state({});
  let loaded = $state(false);
  let thrown: unknown = $state(undefined);
  let running = $state('');
  let result = $state('');
  let progress: Progress | undefined = $state(undefined);
  let choice: Record<string, number> = $state({});
  let numbers: Record<string, string> = $state({});
  let levels: Record<string, number> = $state({});
  let editing = $state(false);
  // Reorder shows a drag handle on every tile and stops the tiles running.
  let reordering = $state(false);
  // While a tile is dragged, or its new order is being saved: the names of a
  // section in the order they are shown.
  let arrangement: Record<string, string[]> = $state({});
  let dragging = $state('');
  // The tile whose picker is open, if any.
  let openName = $state('');
  let savingOrder = $state(false);
  let keyTimer: ReturnType<typeof setTimeout> | undefined;
  // Whether a print is in progress, as of the last time it was looked at.
  let printing = $state(false);
  let stopRequested = false;

  const printerId = $derived(printerIdOf(host, config));
  // The card's settings can take the Edit box away, for a wall screen.
  const mayEdit = $derived(config['editable'] !== false);
  const showEditor = $derived(editing && mayEdit);

  const byText = (a: string, b: string): number =>
    a.localeCompare(b, undefined, { numeric: true, sensitivity: 'base' });

  const NEVER = 100000;
  const inOrder = (key: string, list: Preset[]): Preset[] => {
    const own = arrangement[key];
    if (own !== undefined) {
      return list
        .slice()
        .sort((a, b) => own.indexOf(a.name) - own.indexOf(b.name));
    }
    return list
      .slice()
      .sort(
        (a, b) =>
          (a.order ?? NEVER) - (b.order ?? NEVER) || byText(a.name, b.name),
      );
  };

  // Sections in order, untagged presets last; tiles in their saved order, then
  // by name for any that were never placed.
  const sections = $derived.by((): Section[] => {
    const groups = new Map<string, Preset[]>();
    for (const preset of presets) {
      const list = groups.get(preset.section) ?? [];
      list.push(preset);
      groups.set(preset.section, list);
    }
    const keys = [...groups.keys()].sort((a, b) =>
      a === '' ? 1 : b === '' ? -1 : byText(a, b),
    );
    return keys.map((key) => ({
      key,
      heading:
        key === ''
          ? t('gcode-cards.macros.other')
          : key.replace(NUMBERING, '').trim() || key,
      items: inOrder(key, groups.get(key) ?? []),
    }));
  });
  // No headings at all while nothing is tagged, as before.
  const headed = $derived(sections.some((section) => section.key !== ''));

  const isTemplate = (preset: Preset): boolean =>
    preset.steps.some((step) => PLACEHOLDER.test(step));
  const toolOf = (preset: Preset): number => choice[preset.name] ?? 1;

  // What a template asks the person for, read from its placeholders.
  type Spec = {
    tool: boolean;
    filament: boolean;
    percent: boolean;
    range: { min: number; max: number } | undefined;
  };
  const specOf = (preset: Preset): Spec => {
    const text = preset.steps.join('\n');
    const range = NUMBER.exec(text);
    return {
      tool: text.includes('{tool}'),
      filament: /\{(temp|cool)\}/.test(text),
      percent: text.includes('{percent}'),
      range:
        range === null
          ? undefined
          : { min: Number(range[1]), max: Number(range[2]) },
    };
  };
  const label = (preset: Preset): string => preset.name.replaceAll('-', ' ');

  const optionLabel = (tool: number): string => {
    const material = materials[tool];
    if (material === undefined) return t('gcode-cards.macros.tool-option', { tool });
    return material === ''
      ? t('gcode-cards.macros.tool-option-empty', { tool })
      : t('gcode-cards.macros.tool-option-material', { tool, material });
  };

  type Device = Awaited<ReturnType<typeof host.client.getDevice>>;
  const toolIdOf = (device: Device, index: number): string =>
    device.tools?.gcode_tool_map?.[String(index)] ?? String(index);
  const materialKey = (id: string, leaf: string): string =>
    `/tools/${id}/material_package_instance/package/material/${leaf}`;

  async function load(): Promise<void> {
    try {
      const out = await host.client.listGcodePresets({}, host.signal);
      presets = (out.items ?? []).map((p) => {
        const tags = parseSummary(p.summary ?? '');
        return {
          name: p.name,
          summary: tags.text,
          section: tags.section,
          live: tags.live,
          order: tags.order,
          steps: p.steps ?? [],
        };
      });
      thrown = undefined;
    } catch (error) {
      if (!host.signal.aborted) thrown = error;
    } finally {
      loaded = true;
    }
  }

  /** The filament set in each tool, for the picker. A miss leaves it as it was. */
  async function loadMaterials(): Promise<void> {
    if (printerId === '') return;
    try {
      const device = await host.client.getDevice(
        { path: { device_id: printerId } },
        host.signal,
      );
      const next: Record<number, string> = {};
      let reported = false;
      for (const tool of TOOLS) {
        const raw =
          device.state[materialKey(toolIdOf(device, tool - 1), 'abbreviation')];
        if (typeof raw === 'string') reported = true;
        next[tool] = typeof raw === 'string' ? raw : '';
      }
      // No tool reports a filament, as after the server restarted and before
      // the printer sent it again: that is no data, not six empty tools, so
      // the picker keeps the plain tool numbers.
      materials = reported ? next : {};
    } catch {
      // The picker then shows plain tool numbers.
    }
  }

  $effect(() => {
    // The editor bumps this after a write, which reloads the list here.
    void presetsStamp.value;
    void load();
    void loadMaterials();
  });

  const blocked = (preset: Preset): boolean => printing && !preset.live;

  /** True or false when the printer says; undefined when it could not be asked. */
  async function readPrinting(): Promise<boolean | undefined> {
    if (printerId === '') return undefined;
    try {
      const device = await host.client.getDevice(
        { path: { device_id: printerId } },
        host.signal,
      );
      return [device.state['/state'], device.state['/job/state']].some(
        (state) =>
          typeof state === 'string' && IN_PROGRESS.has(state.toUpperCase()),
      );
    } catch {
      return undefined;
    }
  }

  // Keeps `printing` up to date while the card is on screen.
  $effect(() => {
    if (printerId === '') return;
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const tick = async (): Promise<void> => {
      if (!document.hidden) {
        const now = await readPrinting();
        if (now !== undefined) printing = now;
      }
      if (!stopped) timer = setTimeout(() => void tick(), POLL_MS);
    };
    void tick();
    return () => {
      stopped = true;
      clearTimeout(timer);
    };
  });

  /** Read the picked tool's filament temperature and fill the placeholders in. */
  async function planFor(preset: Preset): Promise<Plan | undefined> {
    const spec = specOf(preset);
    const tool = toolOf(preset);
    const index = tool - 1;
    const parts: string[] = [];
    let temp = 0;

    if (spec.tool) parts.push(t('gcode-cards.macros.detail-tool', { tool }));

    if (spec.filament) {
      const device = await host.client.getDevice(
        { path: { device_id: printerId } },
        host.signal,
      );
      const raw =
        device.state[
          materialKey(toolIdOf(device, index), `properties/${TEMP_KEY}`)
        ];
      if (typeof raw !== 'number' || !Number.isFinite(raw) || raw <= 0) {
        result = t('gcode-cards.macros.no-temp', { tool });
        return undefined;
      }
      temp = Math.round(raw);
      if (temp < TEMP_LOW || temp > TEMP_HIGH) {
        result = t('gcode-cards.macros.bad-temp', { tool, temp });
        return undefined;
      }
      parts.push(t('gcode-cards.macros.detail-temp', { temp }));
    }

    let value = '';
    if (spec.range !== undefined) {
      const typed = (numbers[preset.name] ?? '').trim();
      const n = Number(typed);
      if (!/^\d+$/.test(typed) || n < spec.range.min || n > spec.range.max) {
        result = t('gcode-cards.macros.bad-value', {
          min: spec.range.min,
          max: spec.range.max,
        });
        return undefined;
      }
      value = String(n);
      parts.push(t('gcode-cards.macros.detail-value', { value: n }));
    } else if (spec.percent) {
      const level = levels[preset.name] ?? 0;
      value = String(percentToByte(level));
      parts.push(t('gcode-cards.macros.detail-percent', { percent: level }));
    }

    const lines = preset.steps.map((step) =>
      step
        .replaceAll('{tool}', String(index))
        .replaceAll('{temp}', String(temp))
        .replaceAll('{cool}', String(temp - COOL_BELOW))
        .replace(NUMBER_ALL, value)
        .replaceAll('{percent}', value),
    );
    if (lines.some((line) => line.includes('{') || line.includes('}'))) {
      result = t('gcode-cards.macros.bad-placeholder', { name: preset.name });
      return undefined;
    }
    return { lines, details: parts.join(', ') };
  }

  async function runPreset(preset: Preset): Promise<void> {
    running = preset.name;
    result = '';
    thrown = undefined;
    try {
      const out = await host.client.runPrinterGcodePreset(
        { path: { device_id: printerId, preset: preset.name } },
        host.signal,
      );
      const steps: readonly Step[] = out.steps ?? [];
      const bad = steps.find((s) => s.status === 'refused');
      result =
        bad === undefined
          ? t('gcode-cards.macros.done', {
              name: preset.name,
              done: out.completed,
              total: steps.length,
            })
          : t('gcode-cards.macros.refused', {
              name: preset.name,
              reason: bad.detail ?? bad.machine_reason ?? bad.code ?? bad.gcode,
            });
    } catch (error) {
      if (!host.signal.aborted) thrown = error;
    } finally {
      running = '';
    }
  }

  /**
   * One line to the printer, as its own request. The browser library gives a
   * request 30 seconds, and a line sent behind a long heating or cooling wait
   * can be held longer than that, so this asks the server directly and waits
   * for as long as the server does.
   */
  async function postLine(line: string): Promise<Step | undefined> {
    const response = await fetch(
      `/api/v1/devices/${encodeURIComponent(printerId)}/gcode`,
      {
        method: 'POST',
        credentials: 'same-origin',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ lines: [line] }),
        signal: host.signal,
      },
    );
    if (!response.ok) {
      let reason = `HTTP ${response.status}`;
      try {
        const body = (await response.json()) as { title?: string; detail?: string };
        reason = body.detail ?? body.title ?? reason;
      } catch {
        // The status alone has to do.
      }
      throw new Error(reason);
    }
    const out = (await response.json()) as { steps?: readonly Step[] | null };
    return out.steps?.[0];
  }

  const pause = (ms: number): Promise<void> =>
    new Promise((resolve) => setTimeout(resolve, ms));

  const reasonOf = (step: Step | undefined): string =>
    step === undefined
      ? 'no answer'
      : (step.detail ?? step.machine_reason ?? step.code ?? step.status);

  async function runLines(preset: Preset, ready: Plan): Promise<void> {
    running = preset.name;
    result = '';
    thrown = undefined;
    stopRequested = false;
    const total = ready.lines.length;
    progress = { running: 0, total, line: '', waiting: false };
    let done = 0;
    let failure = '';
    try {
      for (const [index, line] of ready.lines.entries()) {
        // While this line is sent, the one before it is still being executed,
        // because the server holds a line back until the last one has finished.
        const executing = index > 0 ? (ready.lines[index - 1] ?? '') : '';
        progress = { running: index, total, line: executing, waiting: false };
        let step: Step | undefined;
        for (let attempt = 0; attempt <= BUSY_RETRIES; attempt += 1) {
          if (stopRequested) break;
          step = await postLine(line);
          if (step?.status === 'accepted') break;
          const busy =
            step?.status === 'refused' && BUSY_WORDING.test(step.detail ?? '');
          if (!busy || attempt === BUSY_RETRIES) break;
          progress = { running: index, total, line: executing, waiting: true };
          await pause(BUSY_PAUSE_MS);
        }
        if (stopRequested) {
          failure = t('gcode-cards.macros.stopped-by-you');
          break;
        }
        if (step?.status !== 'accepted') {
          failure = reasonOf(step);
          break;
        }
        done += 1;
        progress = { running: done, total, line, waiting: false };
      }
    } catch (error) {
      if (!host.signal.aborted) {
        failure = error instanceof Error ? error.message : String(error);
      }
    } finally {
      progress = undefined;
      running = '';
    }
    result =
      failure === ''
        ? ready.details === ''
          ? t('gcode-cards.macros.done', { name: label(preset), done, total })
          : t('gcode-cards.macros.done-details', {
              name: label(preset),
              details: ready.details,
              done,
              total,
            })
        : t('gcode-cards.macros.stopped-at', {
            name: label(preset),
            step: done + 1,
            total,
            reason: failure,
          });
  }

  const stop = (): void => {
    stopRequested = true;
  };

  /** Writes the shown order of one section back, as [#n] tags. */
  async function saveOrder(key: string): Promise<void> {
    const names = arrangement[key];
    if (names === undefined) return;
    savingOrder = true;
    result = '';
    thrown = undefined;
    try {
      for (const [index, name] of names.entries()) {
        const place = index + 1;
        if (presets.find((p) => p.name === name)?.order === place) continue;
        // The version token covers every stored preset, so it is read afresh
        // before each write.
        const out = await host.client.listGcodePresets({}, host.signal);
        const hit = (out.items ?? []).find((p) => p.name === name);
        if (hit === undefined) continue;
        const tags = parseSummary(hit.summary ?? '');
        await host.client.putGcodePreset(
          {
            path: { name },
            header: { 'If-Match': `"${hit.version}"` },
            body: {
              models: hit.models ?? [],
              steps: hit.steps ?? [],
              summary: composeSummary({ ...tags, order: place }),
              ...(hit.force !== undefined ? { force: hit.force } : {}),
            },
          },
          host.signal,
        );
      }
      result = t('gcode-cards.macros.order-saved');
      bumpPresets();
    } catch (error) {
      if (!host.signal.aborted) thrown = error;
    } finally {
      await load();
      delete arrangement[key];
      savingOrder = false;
    }
  }

  function startDrag(event: PointerEvent, section: Section, preset: Preset): void {
    if (savingOrder || event.button > 0) return;
    event.preventDefault();
    (event.currentTarget as HTMLElement).setPointerCapture(event.pointerId);
    dragging = preset.name;
    arrangement[section.key] = section.items.map((item) => item.name);
  }

  function moveDrag(event: PointerEvent, section: Section): void {
    if (dragging === '') return;
    const over = document
      .elementFromPoint(event.clientX, event.clientY)
      ?.closest<HTMLElement>('[data-tile]');
    if (over === null || over === undefined) return;
    if (over.dataset['section'] !== section.key) return;
    const target = over.dataset['tile'] ?? '';
    const before = arrangement[section.key] ?? [];
    if (target === '' || target === dragging || !before.includes(target)) return;
    const forward = before.indexOf(dragging) < before.indexOf(target);
    const names = before.filter((name) => name !== dragging);
    names.splice(names.indexOf(target) + (forward ? 1 : 0), 0, dragging);
    arrangement[section.key] = names;
  }

  function endDrag(section: Section): void {
    if (dragging === '') return;
    dragging = '';
    void saveOrder(section.key);
  }

  // Arrow keys on a handle move its tile by one place; the save waits for the
  // last key press.
  function nudge(event: KeyboardEvent, section: Section, preset: Preset): void {
    const step =
      event.key === 'ArrowLeft' || event.key === 'ArrowUp'
        ? -1
        : event.key === 'ArrowRight' || event.key === 'ArrowDown'
          ? 1
          : 0;
    if (step === 0 || savingOrder) return;
    event.preventDefault();
    const names = (arrangement[section.key] ?? section.items.map((i) => i.name)).slice();
    const from = names.indexOf(preset.name);
    const to = from + step;
    if (from < 0 || to < 0 || to >= names.length) return;
    names.splice(from, 1);
    names.splice(to, 0, preset.name);
    arrangement[section.key] = names;
    clearTimeout(keyTimer);
    keyTimer = setTimeout(() => void saveOrder(section.key), 900);
  }

  /** Brings a freshly opened picker into view and into focus. */
  function reveal(node: HTMLElement): void {
    node.scrollIntoView({ block: 'nearest' });
    node.querySelector<HTMLElement>('select, input')?.focus();
  }

  // True while a list is being changed with the keyboard, which must not run.
  let viaKeys = false;
  const noteKey = (event: KeyboardEvent): void => {
    viaKeys = !['Enter', 'Escape', 'Tab'].includes(event.key);
  };

  function runFrom(preset: Preset): void {
    openName = '';
    void press(preset);
  }

  async function press(preset: Preset): Promise<void> {
    if (running !== '') return;
    // The shortcut may only be run when no print is in progress, unless it is
    // marked live. Ask the printer now rather than trust the last look, and
    // when it cannot be asked, send nothing.
    if (!preset.live) {
      const now = await readPrinting();
      if (now === undefined) {
        result = t('gcode-cards.macros.state-unknown');
        return;
      }
      printing = now;
      if (now) {
        result = t('gcode-cards.macros.blocked');
        return;
      }
    }
    if (isTemplate(preset)) {
      result = '';
      thrown = undefined;
      running = preset.name;
      let ready: Plan | undefined;
      try {
        ready = await planFor(preset);
      } catch (error) {
        if (!host.signal.aborted) thrown = error;
      } finally {
        running = '';
      }
      if (ready !== undefined) await runLines(preset, ready);
      return;
    }

    await runPreset(preset);
  }
</script>

<svelte:window
  onpointerdown={(event) => {
    if (openName === '') return;
    const target = event.target;
    if (target instanceof Element && target.closest('[data-tile]') !== null) return;
    openName = '';
  }}
/>

<TilePanel
  title={title.trim() === '' ? t('gcode-cards.macros.heading') : title}
>
  {#snippet trailing()}
    {#if mayEdit && printerId !== ''}
      <div class="flex items-center gap-3">
      <label class="flex items-center gap-1.5 text-xs text-muted-foreground">
        <input
          type="checkbox"
          checked={editing}
          disabled={running !== ''}
          onchange={(event) => {
            editing = event.currentTarget.checked;
            if (editing) reordering = false;
            openName = '';
          }}
        />
        {t('gcode-cards.macros.edit-toggle')}
      </label>
      <label class="flex items-center gap-1.5 text-xs text-muted-foreground">
        <input
          type="checkbox"
          checked={reordering}
          disabled={running !== '' || showEditor || savingOrder}
          onchange={(event) => {
            reordering = event.currentTarget.checked;
            openName = '';
          }}
        />
        {t('gcode-cards.macros.reorder-toggle')}
      </label>
      </div>
    {/if}
  {/snippet}
  {#if printerId === ''}
    <p class="text-sm text-muted-foreground">{t('gcode-cards.no-printer')}</p>
  {:else if !loaded}
    <Skeleton
      class="h-16"
      role="status"
      aria-label={t('gcode-cards.macros.loading')}
    />
  {:else}
    <div class="min-h-0 flex-1 overflow-y-auto pt-1">
    {#if showEditor}
      <EditorPanel {printerId} />
    {:else}
    {#if thrown !== undefined}
      <FaultAlert fault={describeFault(thrown)} />
    {/if}

    {#if presets.length === 0 && thrown === undefined}
      <p class="text-sm text-muted-foreground">
        {t('gcode-cards.macros.empty')}
      </p>
    {:else}
      {#if printing}
        <p class="mb-2 text-xs text-muted-foreground" role="status">
          {t('gcode-cards.macros.printing-note')}
        </p>
      {/if}
      <div class="flex flex-col gap-3">
        {#each sections as section (section.key)}
          <div class="flex flex-col gap-1.5">
            {#if headed}
              <h3
                class="text-xs font-semibold uppercase tracking-wide text-muted-foreground"
              >
                {section.heading}
              </h3>
            {/if}
            <div
              class="grid gap-2"
              style="grid-template-columns: repeat(auto-fill, minmax(11rem, 1fr))"
            >
              {#each section.items as preset (preset.name)}
                {@const template = isTemplate(preset)}
                {@const spec = template ? specOf(preset) : undefined}
                {@const picker =
                  spec !== undefined &&
                  (spec.tool || spec.range !== undefined || spec.percent)}
                <div
                  data-tile={preset.name}
                  data-section={section.key}
                  class={`relative min-w-0 ${dragging === preset.name ? 'opacity-50' : ''}`}
                >
                  <button
                    type="button"
                    class={`flex min-h-10 w-full min-w-0 items-center gap-1.5 rounded-lg border bg-secondary px-3 py-2 text-left text-sm font-semibold text-secondary-foreground hover:bg-foreground/10 disabled:cursor-not-allowed disabled:opacity-60 ${reordering ? 'border-dashed border-muted-foreground pr-10' : 'border-input'} ${running === preset.name ? 'animate-pulse' : ''}`}
                    disabled={reordering ||
                      (running !== '' && running !== preset.name) ||
                      blocked(preset)}
                    aria-haspopup={picker ? 'true' : undefined}
                    aria-expanded={picker ? openName === preset.name : undefined}
                    title={blocked(preset)
                      ? t('gcode-cards.macros.blocked')
                      : preset.summary}
                    onclick={() => {
                      if (picker) {
                        openName = openName === preset.name ? '' : preset.name;
                        if (openName === preset.name) void loadMaterials();
                      } else {
                        void press(preset);
                      }
                    }}
                  >
                    <span class="min-w-0 truncate capitalize">
                      {label(preset)}
                    </span>
                    {#if picker}
                      <span class="shrink-0 text-xs text-muted-foreground" aria-hidden="true">
                        {openName === preset.name ? '▴' : '▾'}
                      </span>
                    {/if}
                  </button>
                  {#if picker && spec !== undefined && openName === preset.name && !reordering}
                    <!-- svelte-ignore a11y_no_static_element_interactions -->
                    <div
                      class="absolute left-0 top-full z-20 mt-1 flex w-full min-w-44 flex-col gap-1.5 rounded-lg border border-input bg-background p-2 shadow-lg"
                      use:reveal
                      onkeydown={(event) => {
                        if (event.key === 'Escape') {
                          openName = '';
                        } else if (event.key === 'Enter' && !event.isComposing) {
                          // A list still showing its prompt has nothing chosen.
                          const field = event.target;
                          if (field instanceof HTMLSelectElement && field.value === '') return;
                          event.preventDefault();
                          runFrom(preset);
                        }
                      }}
                    >
                      {#if spec.tool}
                        {@const lastControl = spec.range === undefined && !spec.percent}
                        <select
                          class="min-h-9 w-full rounded-md border border-input bg-background px-2 text-sm"
                          aria-label={t('gcode-cards.macros.tool-label', {
                            name: label(preset),
                          })}
                          value={lastControl ? '' : String(toolOf(preset))}
                          disabled={running !== '' || blocked(preset)}
                          onkeydown={noteKey}
                          onchange={(event) => {
                            const typed = viaKeys;
                            viaKeys = false;
                            if (event.currentTarget.value === '') return;
                            choice[preset.name] = Number(event.currentTarget.value);
                            if (lastControl && !typed) runFrom(preset);
                          }}
                        >
                          {#if lastControl}
                            <option value="" disabled>
                              {t('gcode-cards.macros.pick-tool')}
                            </option>
                          {/if}
                          {#each TOOLS as tool (tool)}
                            <option value={String(tool)}>{optionLabel(tool)}</option>
                          {/each}
                        </select>
                      {/if}
                      {#if spec.range !== undefined}
                        <input
                          type="number"
                          inputmode="numeric"
                          min={spec.range.min}
                          max={spec.range.max}
                          step="1"
                          class="min-h-9 w-full rounded-md border border-input bg-background px-2 text-sm"
                          placeholder={`${spec.range.min}–${spec.range.max}`}
                          aria-label={t('gcode-cards.macros.value-label', {
                            name: label(preset),
                            min: spec.range.min,
                            max: spec.range.max,
                          })}
                          value={numbers[preset.name] ?? ''}
                          disabled={running !== '' || blocked(preset)}
                          oninput={(event) => {
                            numbers[preset.name] = event.currentTarget.value;
                          }}
                        />
                      {:else if spec.percent}
                        <select
                          class="min-h-9 w-full rounded-md border border-input bg-background px-2 text-sm"
                          aria-label={t('gcode-cards.macros.percent-label', {
                            name: label(preset),
                          })}
                          value=""
                          disabled={running !== '' || blocked(preset)}
                          onkeydown={noteKey}
                          onchange={(event) => {
                            const typed = viaKeys;
                            viaKeys = false;
                            if (event.currentTarget.value === '') return;
                            levels[preset.name] = Number(event.currentTarget.value);
                            if (!typed) runFrom(preset);
                          }}
                        >
                          <option value="" disabled>
                            {t('gcode-cards.macros.pick-percent')}
                          </option>
                          {#each PERCENTS as percent (percent)}
                            <option value={String(percent)}>{percent}%</option>
                          {/each}
                        </select>
                      {/if}
                    </div>
                  {/if}
                  {#if reordering}
                    <button
                      type="button"
                      class="absolute right-1.5 top-1/2 flex size-7 -translate-y-1/2 cursor-grab touch-none items-center justify-center rounded-md bg-foreground/10 text-base leading-none text-muted-foreground hover:bg-foreground/20 active:cursor-grabbing"
                      aria-label={t('gcode-cards.macros.reorder-handle', {
                        name: label(preset),
                      })}
                      title={t('gcode-cards.macros.reorder-hint')}
                      onpointerdown={(event) => startDrag(event, section, preset)}
                      onpointermove={(event) => moveDrag(event, section)}
                      onpointerup={() => endDrag(section)}
                      onpointercancel={() => endDrag(section)}
                      onkeydown={(event) => nudge(event, section, preset)}
                    >
                      ⠿
                    </button>
                  {/if}
                </div>
              {/each}
            </div>
          </div>
        {/each}
      </div>
    {/if}

    {#if progress !== undefined}
      <div class="mt-3 flex items-center gap-3 text-xs" role="status">
        <span class="font-semibold">
          {progress.running === 0
            ? t('gcode-cards.macros.starting')
            : t('gcode-cards.macros.progress', {
                step: progress.running,
                total: progress.total,
              })}
        </span>
        <span class="min-w-0 flex-1 truncate font-mono text-muted-foreground">
          {progress.line}{progress.waiting
            ? ` · ${t('gcode-cards.macros.waiting')}`
            : ''}
        </span>
        <Button variant="secondary" onclick={stop}>
          {t('gcode-cards.macros.stop')}
        </Button>
      </div>
    {/if}

    {#if result !== ''}
      <p class="mt-3 text-xs text-muted-foreground" role="status">{result}</p>
    {/if}
    {/if}
    </div>
  {/if}
</TilePanel>
