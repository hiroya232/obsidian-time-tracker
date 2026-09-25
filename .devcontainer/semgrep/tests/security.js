// ruleid: agent.js-dynamic-eval
eval(userInput);

// ok: agent.js-dynamic-eval
eval("1 + 1");

// ruleid: agent.js-dynamic-eval
new Function(userInput);

// ok: agent.js-dynamic-eval
new Function("return 1");

const child_process = require("child_process");

// ruleid: agent.js-child-process-shell
child_process.exec(userInput);

// ok: agent.js-child-process-shell
child_process.exec("git status");

// ruleid: agent.js-child-process-shell
child_process.spawn("git", ["status"], { shell: true });

// ok: agent.js-child-process-shell
child_process.spawn("git", ["status"], { shell: false });
