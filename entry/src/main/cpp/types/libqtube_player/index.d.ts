export interface MpvSnapshot {
  position: number;
  started: boolean;
  paused: boolean;
  buffering: boolean;
  completed: boolean;
  droppedFrames: number;
  height: number;
  aspect: number;
  error: number;
  cacheDuration: number;
  downloadSpeed: number;
  videoBitrate: number;
  fps: number;
  videoWidth: number;
  decoder: string;
  videoFormat: string;
}
export const create: (url: string, surfaceId: string, autoplay: boolean, offset: number, width: number, height: number) => number;
export const poll: (id: number) => MpvSnapshot;
export const setPlaying: (id: number, playing: boolean) => boolean;
export const resize: (id: number, width: number, height: number) => boolean;
export const release: (id: number) => boolean;
export const setCover: (id: number, enabled: boolean) => boolean;
