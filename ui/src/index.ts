import { defineModule } from '@prusa/connect-ui/slots';

import GcodeCard from './cards/gcode-card.svelte';
import LiveCameraCard from './cards/live-camera-card.svelte';
import MacrosCard from './cards/macros-card.svelte';
import StatusCard from './cards/status-card.svelte';
import { holdHost } from './host';
import './styles.css';

export default defineModule((host) => {
  holdHost(host);
  host.register.card('gcode', GcodeCard);
  host.register.card('macros', MacrosCard);
  host.register.card('live', LiveCameraCard);
  host.register.card('status', StatusCard);
});
