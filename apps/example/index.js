/**
 * @format
 */

// First, and as a bare import: sizes TurboImage's caches before anything
// else touches TurboImage. A named import would not do, because Metro's
// inline requires defer a module until one of its values is first read.
// oxlint-disable-next-line import/no-unassigned-import -- run for its side effect
import './src/startup';
import { useEffect, useState } from 'react';
import { AppRegistry } from 'react-native';
import { name as appName } from './app.json';
import { readLaunchLink } from './src/launch';

// App and its screens build fixture URLs at module scope from `BASE`, which
// the launch link can set (`base=`), and reading the link is async. So App is
// required only once the link is read, not imported here: an import would
// evaluate those modules with the default address whenever inline requires
// are off. Read from an effect, as App did before, so Android's activity
// exists by then and `getInitialURL` sees its intent.
function Root() {
  const [App, setApp] = useState(null);
  useEffect(() => {
    readLaunchLink().then(() => setApp(() => require('./App').default));
  }, []);
  return App && <App />;
}

AppRegistry.registerComponent(appName, () => Root);
