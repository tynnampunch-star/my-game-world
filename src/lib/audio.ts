export type AudioSettings = {
  musicEnabled: boolean;
  musicVolume: number;
  sfxVolume: number;
  effectsEnabled: boolean;
  reducedMotion: boolean;
};
const STORAGE_KEY = "mwg_audio_settings_v1";
const defaults: AudioSettings = {
  musicEnabled: true,
  musicVolume: 0.22,
  sfxVolume: 0.72,
  effectsEnabled: true,
  reducedMotion: false,
};
let settings: AudioSettings = { ...defaults };
let context: AudioContext | null = null;
let master: GainNode | null = null;
let musicGain: GainNode | null = null;
let sfxGain: GainNode | null = null;
let musicTimer: number | null = null;
let chordIndex = 0;
let initialized = false;

function clamp(value: number) { return Math.max(0, Math.min(1, value)); }
function readSettings(): AudioSettings {
  try {
    const saved = localStorage.getItem(STORAGE_KEY);
    if (!saved) return { ...defaults };
    const parsed = JSON.parse(saved) as Partial<AudioSettings>;
    return {
      musicEnabled: parsed.musicEnabled ?? defaults.musicEnabled,
      musicVolume: clamp(Number(parsed.musicVolume ?? defaults.musicVolume)),
      sfxVolume: clamp(Number(parsed.sfxVolume ?? defaults.sfxVolume)),
      effectsEnabled: parsed.effectsEnabled ?? defaults.effectsEnabled,
      reducedMotion: parsed.reducedMotion ?? defaults.reducedMotion,
    };
  } catch { return { ...defaults }; }
}
function persist() {
  try { localStorage.setItem(STORAGE_KEY, JSON.stringify(settings)); } catch { /* storage may be unavailable */ }
}
export function getAudioSettings() {
  if (!initialized) { settings = readSettings(); initialized = true; }
  return { ...settings };
}
function ensureAudio() {
  if (typeof window === "undefined") return false;
  if (!context) {
    const Ctx = window.AudioContext || (window as typeof window & { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
    if (!Ctx) return false;
    context = new Ctx();
    master = context.createGain();
    musicGain = context.createGain();
    sfxGain = context.createGain();
    master.gain.value = 0.78;
    musicGain.gain.value = settings.musicVolume;
    sfxGain.gain.value = settings.sfxVolume;
    musicGain.connect(master);
    sfxGain.connect(master);
    master.connect(context.destination);
  }
  if (context.state === "suspended") void context.resume();
  return true;
}
function tone(frequency: number, duration: number, volume: number, wave: OscillatorType = "sine", destination = sfxGain, endFrequency?: number) {
  if (!context || !destination) return;
  const osc = context.createOscillator();
  const gain = context.createGain();
  const now = context.currentTime;
  osc.type = wave;
  osc.frequency.setValueAtTime(frequency, now);
  if (endFrequency) osc.frequency.exponentialRampToValueAtTime(Math.max(1, endFrequency), now + duration);
  gain.gain.setValueAtTime(0.0001, now);
  gain.gain.exponentialRampToValueAtTime(Math.max(0.0002, volume), now + 0.012);
  gain.gain.exponentialRampToValueAtTime(0.0001, now + duration);
  osc.connect(gain); gain.connect(destination);
  osc.start(now); osc.stop(now + duration + 0.025);
}
function playChord() {
  if (!context || !musicGain || !settings.musicEnabled) return;
  const chords = [
    [110.00, 164.81, 220.00],
    [98.00, 146.83, 196.00],
    [82.41, 123.47, 164.81],
    [92.50, 138.59, 185.00],
  ];
  const chord = chords[chordIndex++ % chords.length];
  const now = context.currentTime;
  chord.forEach((frequency, i) => {
    const osc = context!.createOscillator();
    const gain = context!.createGain();
    osc.type = i === 0 ? "sine" : "triangle";
    osc.frequency.value = frequency;
    gain.gain.setValueAtTime(0.0001, now);
    gain.gain.linearRampToValueAtTime(i === 0 ? 0.12 : 0.045, now + 0.8);
    gain.gain.setTargetAtTime(0.0001, now + 3.0, 0.9);
    osc.connect(gain); gain.connect(musicGain!);
    osc.start(now); osc.stop(now + 6);
  });
}
function syncMusic() {
  if (!ensureAudio()) return;
  if (musicGain) musicGain.gain.setTargetAtTime(settings.musicEnabled ? settings.musicVolume : 0, context!.currentTime, 0.15);
  if (settings.musicEnabled && musicTimer === null) {
    playChord();
    musicTimer = window.setInterval(playChord, 4200);
  }
  if (!settings.musicEnabled && musicTimer !== null) {
    window.clearInterval(musicTimer); musicTimer = null;
  }
}
export function unlockAudio() {
  if (!initialized) { settings = readSettings(); initialized = true; }
  syncMusic();
}
export function setMusicEnabled(enabled: boolean) {
  settings.musicEnabled = enabled; persist(); syncMusic();
  if (musicGain && context) musicGain.gain.setTargetAtTime(enabled ? settings.musicVolume : 0, context.currentTime, 0.12);
}
export function setMusicVolume(value: number) {
  settings.musicVolume = clamp(value); persist();
  if (musicGain && context && settings.musicEnabled) musicGain.gain.setTargetAtTime(settings.musicVolume, context.currentTime, 0.08);
}
export function setSfxVolume(value: number) {
  settings.sfxVolume = clamp(value); persist();
  if (sfxGain && context) sfxGain.gain.setTargetAtTime(settings.sfxVolume, context.currentTime, 0.08);
}
export function setEffectsEnabled(enabled: boolean) { settings.effectsEnabled = enabled; persist(); }
export function setReducedMotion(enabled: boolean) { settings.reducedMotion = enabled; persist(); }
export function playUiClick() {
  if (!settings.effectsEnabled || settings.sfxVolume <= 0 || !ensureAudio()) return;
  tone(520, 0.07, 0.11, "sine", sfxGain, 760);
}
export function playSuccess() {
  if (!settings.effectsEnabled || settings.sfxVolume <= 0 || !ensureAudio()) return;
  tone(523.25, 0.14, 0.14); window.setTimeout(() => tone(659.25, 0.16, 0.13), 95);
  window.setTimeout(() => tone(783.99, 0.22, 0.12), 195);
}
export function playNotification() {
  if (!settings.effectsEnabled || settings.sfxVolume <= 0 || !ensureAudio()) return;
  tone(660, 0.11, 0.12, "triangle");
  window.setTimeout(() => tone(880, 0.16, 0.1, "triangle"), 135);
}
export function playWhoosh() {
  if (!settings.effectsEnabled || settings.sfxVolume <= 0 || !ensureAudio() || !context || !sfxGain) return;
  const buffer = context.createBuffer(1, Math.floor(context.sampleRate * 0.22), context.sampleRate);
  const data = buffer.getChannelData(0);
  for (let i = 0; i < data.length; i++) data[i] = (Math.random() * 2 - 1) * (1 - i / data.length);
  const source = context.createBufferSource(); const filter = context.createBiquadFilter(); const gain = context.createGain();
  source.buffer = buffer; filter.type = "lowpass"; filter.frequency.setValueAtTime(1500, context.currentTime); filter.frequency.exponentialRampToValueAtTime(180, context.currentTime + 0.2);
  gain.gain.setValueAtTime(0.12, context.currentTime); gain.gain.exponentialRampToValueAtTime(0.0001, context.currentTime + 0.22);
  source.connect(filter); filter.connect(gain); gain.connect(sfxGain); source.start();
}
