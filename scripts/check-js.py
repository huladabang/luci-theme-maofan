from pathlib import Path
import re

p = Path(__file__).resolve().parents[1]
s = """globalThis._ = function(s) { return s; };
globalThis.N_ = function(s) { return s; };
if (!String.prototype.format) {
	String.prototype.format = function() {
		var args = arguments, i = 0;
		return this.replace(/%[sd]/g, function() { return String(args[i++]); });
	};
}

""" + (p / 'packages/luci-app-maofan/htdocs/luci-static/resources/maofan/core.js').read_text()
s = s.replace("'require baseclass';", '')
s = re.sub(r'return\s+baseclass\.extend\(\s*(\{[\s\S]*?\})\s*\)\s*;', r'export default \1;', s)
(p / 'tests/core-runtime.mjs').write_text(s)
