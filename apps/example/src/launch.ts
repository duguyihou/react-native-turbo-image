// The deep link the app was launched with, read once before App and its
// screens load (index.js). Two things come from it: the first screen
// (App.tsx) and the fixture server's address (`base`, fixtures.ts).
import { Linking, Platform, Settings } from 'react-native';

export type Link = { screen: string; params: Record<string, string> };

// `turboimageexample://<screen>?<query>` → its screen and query parameters.
// Anything else → null.
export function parseLink(url: string | null): Link | null {
  const match = url?.match(/^turboimageexample:\/\/([a-z]+)\/?(?:\?(.*))?$/i);
  if (!match) {
    return null;
  }
  const [, screen, query = ''] = match;
  const params = Object.fromEntries(
    query
      .split('&')
      .filter(Boolean)
      .map((pair) => pair.split('=').map(decodeURIComponent) as [string, string])
  );
  return { screen: screen!.toLowerCase(), params };
}

// `undefined` until readLaunchLink resolves.
let launch: Link | null | undefined;

export async function readLaunchLink(): Promise<void> {
  // The `-launchURL` launch argument (iOS), else the link that opened the app.
  const launchArgument = Platform.OS === 'ios' ? Settings.get('launchURL') : undefined;
  let url: string | null | undefined;
  try {
    url = await Linking.getInitialURL();
  } catch {
    // No link: the app opens on Home with the default fixture server.
  }
  launch = parseLink(url ?? (typeof launchArgument === 'string' ? launchArgument : null));
}

// Throws if read before readLaunchLink resolved, since a module that read it
// earlier would keep a value the launch link may override.
export function launchLink(): Link | null {
  if (launch === undefined) {
    throw new Error('launchLink() read before index.js read the launch link');
  }
  return launch;
}
