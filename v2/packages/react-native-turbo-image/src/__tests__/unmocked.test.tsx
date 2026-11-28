// An app's own Jest tests render screens that hold <TurboImage> without
// mocking it, as they could with 1.x: React Native's Jest setup stands in
// for native views, but no TurboModule is registered there.

import { expect, it } from '@jest/globals';
import { act } from 'react';
import { create } from 'react-test-renderer';
import type { ReactTestRenderer } from 'react-test-renderer';

import { TurboImage } from '../index';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

it('renders without a native module', () => {
  let renderer!: ReactTestRenderer;
  act(() => {
    renderer = create(<TurboImage source={{ uri: 'https://cdn.example.com/avatars/ada.jpg' }} />);
  });
  expect(renderer.toJSON()).not.toBeNull();
});
