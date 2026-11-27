import { registerHooks } from 'node:module';
import { readFileSync } from 'node:fs';

// Match Wrangler's extensionless TypeScript and text-module imports in Node tests.
registerHooks({
  resolve(specifier, context, next) {
    if (specifier.startsWith('.') && !/\.[a-z]+$/i.test(specifier)) {
      return next(specifier + '.ts', context);
    }
    return next(specifier, context);
  },
  load(url, context, next) {
    if (url.endsWith('.txt')) return {
      format: 'module', shortCircuit: true,
      source: 'export default ' + JSON.stringify(readFileSync(new URL(url), 'utf8'))
    };
    return next(url, context);
  }
});
