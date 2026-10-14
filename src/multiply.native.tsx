import { NitroModules } from 'react-native-nitro-modules';
import type { NitroMedia } from './NitroMedia.nitro';

const NitroMediaHybridObject =
  NitroModules.createHybridObject<NitroMedia>('NitroMedia');

export function multiply(a: number, b: number): number {
  return NitroMediaHybridObject.multiply(a, b);
}
