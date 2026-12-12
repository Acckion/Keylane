import Foundation

/// A single type registry for classic React and both JSX entry points.
/// Each wrapper commits a hook-owning child and publishes its result in a sibling.
enum MacOSAsyncReact {
    private static let root = "node_modules/@keylane/react-jsx-dev/"
    static let files: [MacOSExtensionBuild.File] = [
        .init(path: root + "async.cjs", body: Data(adapter.utf8)),
        .init(path: root + "react.cjs", body: Data(react.utf8)),
        .init(path: root + "jsx.cjs", body: Data(jsx.utf8)),
        .init(path: root + "index.js", body: Data(dev.utf8))
    ]

    private static let react = #"""
const React = require('../../react/index.js');
const { wrap } = require('./async.cjs');
Object.assign(exports, React, { createElement: wrap(React.createElement) });
exports.default = exports;
"""#
    private static let jsx = #"""
const runtime = require('../../react/jsx-runtime.js');
const { wrap } = require('./async.cjs');
Object.assign(exports, runtime, { jsx: wrap(runtime.jsx), jsxs: wrap(runtime.jsxs) });
exports.default = exports;
"""#
    private static let dev = #"""
const dev = require('../../react/jsx-dev-runtime.js');
const runtime = require('./jsx.cjs');
// Retain the original development-only helpers when present.
module.exports = Object.assign(runtime, dev);
"""#
    private static let adapter = #"""
const React = require('../../react/index.js');
const registry = new WeakMap();
const pending = new Map();
const Page = React.createContext(undefined);
exports.Page = Page;
exports.isPending = page => pending.has(page);

function bridge(Component) {
  // Publishing a promise must not invoke the async body again. Its own hook
  // updates, on the other hand, must be able to start a fresh request.
  function Invocation({ input, publish }) {
    const page = React.useContext(Page);
    let current = false;
    const finish = result => {
      if (!current) return;
      retire();
      publish(result);
    };
    function retire() {
      current = false;
      const group = pending.get(page);
      if (group?.delete(retire) && !group.size) pending.delete(page);
    }
    React.useLayoutEffect(() => {
      current = true;
      if (!pending.has(page)) pending.set(page, new Set());
      pending.get(page).add(retire);
      return retire;
    });
    Promise.resolve(Component(input)).then(
      value => finish({ value }),
      error => finish({ error })
    );
    return null;
  }
  return function AsyncBoundary(props) {
    const [result, publish] = React.useState(null);
    const invocation = React.useMemo(() => React.createElement(Invocation, { input: props, publish }), [props]);
    if (result && 'error' in result) throw result.error ?? new Error('Async component failed');
    return React.createElement(React.Fragment, null, invocation, result?.value);
  };
}

exports.wrap = factory => (type, ...args) => {
  if (typeof type !== 'function' || type.constructor?.name !== 'AsyncFunction') return factory(type, ...args);
  let adapted = registry.get(type);
  if (!adapted) {
    adapted = bridge(type);
    registry.set(type, adapted);
  }
  return factory(adapted, ...args);
};
"""#
}
