<!--
  The macro editor: add, change and delete the stored G-code presets the
  Macros card shows, in place of its buttons while its Edit box is ticked. A
  preset is stored in Connect, so nothing here needs a rebuild. Writing one needs the configure_resource right; without it the
  server refuses and the card says so.

  The server's version token covers every stored resource, not one preset, so
  each write reads it again just before it quotes it.
-->
<script lang="ts">
  import { describeFault } from '@prusa/connect-ui/i18n';
  import {
    Button,
    FaultAlert,
    Input,
    Skeleton,
    Textarea,
  } from '@prusa/connect-ui/primitives';

  import { heldHost } from '../host';
  import { bumpPresets } from './presets-stamp.svelte';
  import { composeSummary, parseSummary } from './summary-tags';

  let { printerId }: { printerId: string } = $props();

  const host = heldHost();
  const t = host.t;

  type Item = {
    name: string;
    section: string;
    summary: string;
    steps: string[];
    models: string[];
    live: boolean;
    order: number | undefined;
    force: boolean | undefined;
    version: string;
  };
  type Form = {
    original: Item | undefined;
    name: string;
    section: string;
    summary: string;
    stepsText: string;
    pinned: boolean;
    live: boolean;
  };

  const NAME = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/;
  const PRINTABLE = /^[\x20-\x7e]+$/;
  const LINE_START = /^[GMT](\d|\{(tool|temp|cool)\})/i;
  const UNKNOWN_PLACEHOLDER =
    /\{(?!(tool|temp|cool|percent)\}|number:\d{1,4}-\d{1,4}\})[^}]*\}/;
  const NUMBER_ALL = /\{number:(\d{1,4})-(\d{1,4})\}/g;
  // Placeholders the chips under the lines box put in at the cursor.
  const INSERTS: readonly { text: string; label: string }[] = [
    { text: '{tool}', label: 'Tool 1-8' },
    { text: '{number:0-300}', label: 'Nozzle temp' },
    { text: '{number:0-120}', label: 'Bed temp' },
    { text: '{number:0-100}', label: 'Number 0-100' },
    { text: '{percent}', label: 'Percent' },
  ];
  const MAX_LINE = 256;

  let items: Item[] = $state([]);
  let loaded = $state(false);
  let thrown: unknown = $state(undefined);
  let form: Form | undefined = $state(undefined);
  let problem = $state('');
  let notice = $state('');
  let saving = $state(false);
  let armedDelete = $state('');
  let deviceModel = $state('');
  let armTimer: ReturnType<typeof setTimeout> | undefined;
  // Where the cursor last was in the lines box; null means the end.
  let caret: number | null = null;

  const sections = $derived(
    [...new Set(items.map((item) => item.section).filter((s) => s !== ''))].sort(
      (a, b) => a.localeCompare(b, undefined, { numeric: true }),
    ),
  );

  const parse = (p: {
    name: string;
    summary?: string | undefined;
    steps: string[] | null;
    models?: string[] | null | undefined;
    force?: boolean | undefined;
    version: string;
  }): Item => {
    const tags = parseSummary(p.summary ?? '');
    return {
      name: p.name,
      section: tags.section,
      summary: tags.text,
      live: tags.live,
      order: tags.order,
      steps: p.steps ?? [],
      models: p.models ?? [],
      force: p.force,
      version: p.version,
    };
  };

  async function load(): Promise<void> {
    try {
      const out = await host.client.listGcodePresets({}, host.signal);
      items = (out.items ?? [])
        .map(parse)
        .sort((a, b) => a.name.localeCompare(b.name));
      thrown = undefined;
    } catch (error) {
      if (!host.signal.aborted) thrown = error;
    } finally {
      loaded = true;
    }
  }

  $effect(() => {
    void load();
    return () => clearTimeout(armTimer);
  });

  async function readModel(): Promise<void> {
    if (printerId === '') return;
    try {
      const device = await host.client.getDevice(
        { path: { device_id: printerId } },
        host.signal,
      );
      deviceModel = typeof device.model === 'string' ? device.model : '';
    } catch {
      deviceModel = '';
    }
  }

  function openNew(): void {
    notice = '';
    problem = '';
    thrown = undefined;
    caret = null;
    form = {
      original: undefined,
      name: '',
      section: '',
      summary: '',
      stepsText: '',
      pinned: true,
      live: false,
    };
    void readModel();
  }

  function openEdit(item: Item): void {
    notice = '';
    problem = '';
    thrown = undefined;
    caret = null;
    form = {
      original: item,
      name: item.name,
      section: item.section,
      summary: item.summary,
      stepsText: item.steps.join('\n'),
      pinned: item.models.length > 0,
      live: item.live,
    };
    void readModel();
  }

  function insert(placeholder: string): void {
    const f = form;
    if (f === undefined) return;
    const at = Math.min(caret ?? f.stepsText.length, f.stepsText.length);
    f.stepsText = f.stepsText.slice(0, at) + placeholder + f.stepsText.slice(at);
    caret = at + placeholder.length;
  }

  const cancel = (): void => {
    form = undefined;
    problem = '';
    thrown = undefined;
  };

  type Built =
    | { error: string }
    | {
        name: string;
        body: {
          models: string[];
          steps: string[];
          summary: string;
          force?: boolean;
        };
      };

  function build(f: Form): Built {
    const name = f.name.trim();
    if (!NAME.test(name)) return { error: t('gcode-cards.editor.bad-name') };
    const lines = f.stepsText
      .split('\n')
      .map((line) => line.trim())
      .filter((line) => line !== '');
    if (lines.length === 0) return { error: t('gcode-cards.editor.no-steps') };
    for (const [index, line] of lines.entries()) {
      const n = index + 1;
      if (!PRINTABLE.test(line) || line.length > MAX_LINE) {
        return { error: t('gcode-cards.editor.bad-line', { n }) };
      }
      if (!LINE_START.test(line)) {
        return {
          error: t('gcode-cards.editor.bad-start', { n, example: 'T{tool}' }),
        };
      }
      if (UNKNOWN_PLACEHOLDER.test(line)) {
        return {
          error: t('gcode-cards.editor.bad-placeholder', {
            n,
            tool: '{tool}',
            temp: '{temp}',
            cool: '{cool}',
            percent: '{percent}',
            range: '{number:0-300}',
          }),
        };
      }
    }
    const text = lines.join('\n');
    const ranges = [...text.matchAll(NUMBER_ALL)];
    if (new Set(ranges.map((m) => m[0])).size > 1) {
      return { error: t('gcode-cards.editor.one-number') };
    }
    if (ranges.some((m) => Number(m[1]) > Number(m[2]))) {
      return { error: t('gcode-cards.editor.bad-range') };
    }
    if (ranges.length > 0 && text.includes('{percent}')) {
      return { error: t('gcode-cards.editor.number-and-percent') };
    }
    const section = f.section.trim();
    if (section.includes(']')) {
      return { error: t('gcode-cards.editor.bad-section') };
    }
    if (section.toLowerCase() === 'live') {
      return { error: t('gcode-cards.editor.bad-section-live') };
    }
    const summary = f.summary.replace(/\s+/g, ' ').trim();
    const full = composeSummary({
      section,
      live: f.live,
      order: f.original?.order,
      text: summary,
    });
    const keep = f.original?.models ?? [];
    const pin = keep.length > 0 ? keep : deviceModel !== '' ? [deviceModel] : [];
    const body: { models: string[]; steps: string[]; summary: string; force?: boolean } = {
      models: f.pinned ? pin : [],
      steps: lines,
      summary: full,
    };
    if (f.original?.force !== undefined) body.force = f.original.force;
    return { name, body };
  }

  /** The token as it stands now, because it covers every stored resource. */
  async function freshVersion(name: string): Promise<string> {
    const out = await host.client.listGcodePresets({}, host.signal);
    const hit = (out.items ?? []).find((p) => p.name === name);
    if (hit === undefined) throw new Error(t('gcode-cards.editor.gone', { name }));
    return hit.version;
  }

  async function submit(dryRun: boolean): Promise<void> {
    const current = form;
    if (current === undefined || saving) return;
    const built = build(current);
    if ('error' in built) {
      problem = built.error;
      return;
    }
    problem = '';
    notice = '';
    thrown = undefined;
    saving = true;
    try {
      const header: { 'If-Match'?: string; 'If-None-Match'?: string } = {};
      // A new name is a new shortcut: it is written first, and the old one is
      // removed only once that has worked, so a failure loses nothing.
      const renamed =
        current.original !== undefined && built.name !== current.original.name;
      if (current.original === undefined || renamed) {
        header['If-None-Match'] = '*';
      } else {
        header['If-Match'] = `"${await freshVersion(current.original.name)}"`;
      }
      await host.client.putGcodePreset(
        {
          path: { name: built.name },
          ...(dryRun ? { query: { dry_run: true } } : {}),
          header,
          body: built.body,
        },
        host.signal,
      );
      if (dryRun) {
        notice = t('gcode-cards.editor.checked');
      } else {
        if (renamed && current.original !== undefined) {
          const old = current.original.name;
          await host.client.deleteGcodePreset(
            {
              path: { name: old },
              header: { 'If-Match': `"${await freshVersion(old)}"` },
            },
            host.signal,
          );
        }
        notice = t('gcode-cards.editor.saved', { name: built.name });
        form = undefined;
        await load();
        bumpPresets();
      }
    } catch (error) {
      if (!host.signal.aborted) thrown = error;
    } finally {
      saving = false;
    }
  }

  async function remove(item: Item): Promise<void> {
    saving = true;
    armedDelete = '';
    notice = '';
    thrown = undefined;
    try {
      const version = await freshVersion(item.name);
      await host.client.deleteGcodePreset(
        { path: { name: item.name }, header: { 'If-Match': `"${version}"` } },
        host.signal,
      );
      notice = t('gcode-cards.editor.deleted', { name: item.name });
      await load();
      bumpPresets();
    } catch (error) {
      if (!host.signal.aborted) thrown = error;
    } finally {
      saving = false;
    }
  }

  function pressDelete(item: Item): void {
    if (saving) return;
    if (armedDelete === item.name) {
      void remove(item);
      return;
    }
    armedDelete = item.name;
    clearTimeout(armTimer);
    armTimer = setTimeout(() => {
      armedDelete = '';
    }, 4000);
  }

  const label = (name: string): string => name.replaceAll('-', ' ');
</script>

{#if !loaded}
    <Skeleton class="h-16" role="status" aria-label={t('gcode-cards.macros.loading')} />
  {:else}
    <div>
      {#if thrown !== undefined}
        <div class="mb-2"><FaultAlert fault={describeFault(thrown)} /></div>
      {/if}

      {#if form === undefined}
        <div class="mb-3">
          <Button onclick={openNew}>{t('gcode-cards.editor.new')}</Button>
        </div>

        {#if items.length === 0}
          <p class="text-sm text-muted-foreground">
            {t('gcode-cards.editor.empty')}
          </p>
        {:else}
          <ul class="flex flex-col gap-2">
            {#each items as item (item.name)}
              <li class="flex items-center gap-2">
                <div class="min-w-0 flex-1">
                  <div class="truncate text-sm capitalize">{label(item.name)}</div>
                  <div class="truncate text-xs text-muted-foreground">
                    {item.section === ''
                      ? t('gcode-cards.macros.other')
                      : item.section.replace(/^\d+[\s.:)-]+/, '') || item.section}
                    · {t('gcode-cards.editor.steps-count', { count: item.steps.length })}{item.live
                      ? ` · ${t('gcode-cards.editor.live-badge')}`
                      : ''}
                  </div>
                </div>
                <Button
                  variant="secondary"
                  disabled={saving}
                  onclick={() => openEdit(item)}
                >
                  {t('gcode-cards.editor.edit')}
                </Button>
                <Button
                  variant={armedDelete === item.name ? 'default' : 'secondary'}
                  disabled={saving}
                  onclick={() => pressDelete(item)}
                >
                  {armedDelete === item.name
                    ? t('gcode-cards.editor.delete-confirm')
                    : t('gcode-cards.editor.delete')}
                </Button>
              </li>
            {/each}
          </ul>
        {/if}
      {:else}
        {@const f = form}
        <div class="flex flex-col gap-3">
          <label class="flex flex-col gap-1">
            <span class="text-xs font-semibold">{t('gcode-cards.editor.name')}</span>
            <Input
              value={f.name}
              oninput={(event) => (f.name = event.currentTarget.value)}
              class="font-mono"
              autocomplete="off"
              autocapitalize="none"
              spellcheck={false}
            />
            <span class="text-xs text-muted-foreground">
              {f.original === undefined
                ? t('gcode-cards.editor.name-hint')
                : t('gcode-cards.editor.rename-hint')}
            </span>
          </label>

          <div class="flex flex-col gap-1">
            <label class="flex flex-col gap-1">
              <span class="text-xs font-semibold">{t('gcode-cards.editor.section')}</span>
              <Input
                value={f.section}
                oninput={(event) => (f.section = event.currentTarget.value)}
                autocomplete="off"
              />
            </label>
            {#if sections.length > 0}
              <div class="flex flex-wrap gap-1">
                {#each sections as name (name)}
                  <button
                    type="button"
                    class="min-h-7 rounded-md border border-input bg-background px-2 text-xs"
                    onclick={() => (f.section = name)}
                  >
                    {name}
                  </button>
                {/each}
              </div>
            {/if}
            <span class="text-xs text-muted-foreground">
              {t('gcode-cards.editor.section-hint')}
            </span>
          </div>

          <label class="flex flex-col gap-1">
            <span class="text-xs font-semibold">{t('gcode-cards.editor.summary')}</span>
            <Input
              value={f.summary}
              oninput={(event) => (f.summary = event.currentTarget.value)}
              autocomplete="off"
            />
          </label>

          <label class="flex flex-col gap-1">
            <span class="text-xs font-semibold">{t('gcode-cards.editor.steps')}</span>
            <Textarea
              bind:value={f.stepsText}
              onkeyup={(event) => (caret = event.currentTarget.selectionStart)}
              onclick={(event) => (caret = event.currentTarget.selectionStart)}
              onblur={(event) => (caret = event.currentTarget.selectionStart)}
              rows={6}
              class="font-mono text-xs"
              spellcheck={false}
              autocomplete="off"
              autocapitalize="characters"
            />
            <span class="text-xs text-muted-foreground">
              {t('gcode-cards.editor.steps-hint', {
                tool: '{tool}',
                temp: '{temp}',
                cool: '{cool}',
                range: '{number:0-300}',
                percent: '{percent}',
              })}
            </span>
          </label>

          <div class="flex flex-wrap items-center gap-1">
            <span class="text-xs text-muted-foreground">
              {t('gcode-cards.editor.insert')}
            </span>
            {#each INSERTS as chip (chip.text)}
              <button
                type="button"
                class="min-h-7 rounded-md border border-input bg-background px-2 font-mono text-xs"
                title={chip.label}
                onclick={() => insert(chip.text)}
              >
                {chip.text}
              </button>
            {/each}
          </div>

          <div class="flex flex-col gap-1">
            <label class="flex items-center gap-2 text-sm">
              <input
                type="checkbox"
                checked={f.live}
                onchange={(event) => (f.live = event.currentTarget.checked)}
              />
              {t('gcode-cards.editor.live')}
            </label>
            <span class="text-xs text-muted-foreground">
              {t('gcode-cards.editor.live-hint')}
            </span>
          </div>

          <label class="flex items-center gap-2 text-sm">
            <input
              type="checkbox"
              checked={f.pinned}
              onchange={(event) => (f.pinned = event.currentTarget.checked)}
            />
            {(f.original?.models[0] ?? deviceModel) === ''
              ? t('gcode-cards.editor.pin-unknown')
              : t('gcode-cards.editor.pin', {
                  model: f.original?.models[0] ?? deviceModel,
                })}
          </label>

          {#if problem !== ''}
            <p class="text-sm font-semibold" role="alert">{problem}</p>
          {/if}

          <div class="flex flex-wrap gap-2">
            <Button pending={saving} onclick={() => void submit(false)}>
              {t('gcode-cards.editor.save')}
            </Button>
            <Button
              variant="secondary"
              disabled={saving}
              onclick={() => void submit(true)}
            >
              {t('gcode-cards.editor.check')}
            </Button>
            <Button variant="secondary" disabled={saving} onclick={cancel}>
              {t('gcode-cards.editor.cancel')}
            </Button>
          </div>
        </div>
      {/if}

      {#if notice !== ''}
        <p class="mt-3 text-xs text-muted-foreground" role="status">{notice}</p>
      {/if}
    </div>
{/if}
