// SPDX-License-Identifier: GPL-2.0-only
// Calls one method of the rpcd plugin the way rpcd does and prints the reply.
//   ucode -L <libdir> rpcd_driver.uc <rpcd.uc> <method> [<json args>]
'use strict';

let plugin = loadfile(ARGV[0], { strict_declarations: true })();
let m = plugin.custos[ARGV[1]];
let args = length(ARGV) > 2 ? json(ARGV[2]) : {};
let res = m.call({ args });
// apply.json carries a timestamp; everything else is deterministic
if (type(res?.apply) == 'object')
	delete res.apply.time;
print(sprintf('%.J', res), '\n');
