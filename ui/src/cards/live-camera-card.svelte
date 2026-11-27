<!--
  A dashboard card with the live WebRTC view of a Buddy3D camera.

  The camera makes the WebRTC offer and this browser answers it, through the
  Buddy3D camera extension's own routes. The video goes straight from the
  camera to this browser, so the browser must be able to reach the camera's
  address, which on one network it can. Nothing is played until Play is
  pressed, unless the card is set to start by itself.
-->
<script lang="ts">
  import { Button, TilePanel } from '@prusa/connect-ui/primitives';
  import type { CardProps } from '@prusa/connect-ui/slots';
  import { onDestroy, onMount, untrack } from 'svelte';

  import { heldHost } from '../host';

  let { config, title }: CardProps = $props();

  const host = heldHost();
  const t = host.t;

  /** The camera extension's routes, under its namespace. */
  const ROUTES = '/api/v1/modules/com.github.aux.prusa3d.buddy3d-camera';

  /** How long the browser gathers its own candidates before it answers anyway. */
  const GATHER_MS = 3000;

  const camera = $derived(
    typeof config['camera'] === 'string' ? config['camera'] : '',
  );
  const autoplay = $derived(config['autoplay'] === true);

  let video: HTMLVideoElement | undefined = $state();
  let phase = $state<'idle' | 'starting' | 'playing' | 'failed'>('idle');
  let said = $state('');

  let peer: RTCPeerConnection | undefined;
  let session: { camera: string; id: string } | undefined;
  // Counts each start, so a start that was stopped while it waited gives up.
  let run = 0;

  const json = { 'content-type': 'application/json' };

  // The extension answers a refusal as {code, message}.
  const refusal = async (response: Response): Promise<string> => {
    try {
      const body = (await response.json()) as { message?: unknown };
      if (typeof body.message === 'string' && body.message !== '') return body.message;
    } catch {
      // Not a document of ours; the status says enough.
    }

    return `${response.status}`;
  };

  // The camera's candidates are in its offer and the route answers once, so
  // the answer waits until the browser has every candidate of its own.
  const gathered = (pc: RTCPeerConnection): Promise<void> =>
    new Promise((resolve) => {
      if (pc.iceGatheringState === 'complete') {
        resolve();

        return;
      }
      const timer = setTimeout(resolve, GATHER_MS);
      pc.addEventListener('icegatheringstatechange', () => {
        if (pc.iceGatheringState !== 'complete') return;
        clearTimeout(timer);
        resolve();
      });
    });

  const release = (): void => {
    peer?.close();
    peer = undefined;
    if (video !== undefined) video.srcObject = null;
    const held = session;
    session = undefined;
    if (held !== undefined) {
      void fetch(
        `${ROUTES}/cameras/${encodeURIComponent(held.camera)}/live/${encodeURIComponent(held.id)}`,
        { method: 'DELETE', credentials: 'same-origin' },
      ).catch(() => undefined);
    }
  };

  const stop = (): void => {
    run += 1;
    release();
    phase = 'idle';
    said = '';
  };

  const start = async (): Promise<void> => {
    if (camera === '' || phase === 'starting' || phase === 'playing') return;
    run += 1;
    const mine = run;
    release();
    phase = 'starting';
    said = '';

    try {
      const name = encodeURIComponent(camera);
      const begun = await fetch(`${ROUTES}/cameras/${name}/live`, {
        method: 'POST',
        credentials: 'same-origin',
        signal: host.signal,
      });
      if (!begun.ok) throw new Error(await refusal(begun));
      const live = (await begun.json()) as { session: string; offer: string };
      session = { camera, id: live.session };
      if (mine !== run) {
        release();

        return;
      }

      // On the same network as the camera, its host candidates reach it, so
      // no STUN or TURN server is named.
      const pc = new RTCPeerConnection();
      peer = pc;
      pc.ontrack = (event) => {
        if (video !== undefined) {
          video.srcObject = event.streams[0] ?? new MediaStream([event.track]);
        }
      };
      pc.onconnectionstatechange = () => {
        if (mine !== run) return;
        if (pc.connectionState === 'connected') phase = 'playing';
        if (pc.connectionState === 'failed') {
          phase = 'failed';
          said = t('gcode-cards.live.failed');
        }
      };
      // The firmware opens its ping-pong channel and answers on it by itself.
      pc.ondatachannel = () => undefined;

      await pc.setRemoteDescription({ type: 'offer', sdp: live.offer });
      await pc.setLocalDescription(await pc.createAnswer());
      await gathered(pc);
      if (mine !== run || pc.localDescription === null) return;

      const answered = await fetch(
        `${ROUTES}/cameras/${name}/live/${encodeURIComponent(live.session)}/answer`,
        {
          method: 'POST',
          credentials: 'same-origin',
          headers: json,
          body: JSON.stringify({ answer: pc.localDescription.sdp }),
          signal: host.signal,
        },
      );
      if (!answered.ok) throw new Error(await refusal(answered));
    } catch (error) {
      if (mine !== run) return;
      release();
      phase = 'failed';
      const detail = error instanceof Error ? error.message : '';
      said = detail === '' ? t('gcode-cards.live.failed') : detail;
    }
  };

  onMount(() => {
    if (autoplay && camera !== '') void start();
  });

  // A changed camera setting ends the view it was playing.
  let seen: string | undefined;
  $effect(() => {
    const now = camera;
    if (seen === undefined) {
      seen = now;

      return;
    }
    if (now === seen) return;
    seen = now;
    untrack(stop);
  });

  onDestroy(() => {
    run += 1;
    release();
  });
</script>

<TilePanel title={title.trim() === '' ? t('gcode-cards.live.heading') : title}>
  {#if camera === ''}
    <p class="text-sm text-muted-foreground">{t('gcode-cards.live.pick')}</p>
  {:else}
    <div class="flex h-full min-h-0 flex-col gap-2">
      <div
        class="relative aspect-video min-h-0 w-full overflow-hidden rounded-sm bg-black"
      >
        <video
          bind:this={video}
          class="absolute inset-0 size-full object-contain"
          autoplay
          muted
          playsinline
          controls={phase === 'playing'}
          controlslist="nodownload noremoteplayback"
        ></video>
        {#if phase !== 'playing'}
          <div
            class="absolute inset-0 flex flex-col items-center justify-center gap-2 p-3 text-center text-sm text-white"
          >
            {#if phase === 'starting'}
              <p>{t('gcode-cards.live.starting')}</p>
            {:else if phase === 'failed'}
              <p>{said}</p>
              <Button variant="secondary" onclick={() => void start()}>
                {t('gcode-cards.live.retry')}
              </Button>
            {:else}
              <Button onclick={() => void start()}>
                {t('gcode-cards.live.play')}
              </Button>
            {/if}
          </div>
        {/if}
      </div>
      {#if phase === 'playing' || phase === 'starting'}
        <div class="flex justify-end">
          <Button variant="secondary" onclick={stop}>
            {t('gcode-cards.live.stop')}
          </Button>
        </div>
      {/if}
    </div>
  {/if}
</TilePanel>
