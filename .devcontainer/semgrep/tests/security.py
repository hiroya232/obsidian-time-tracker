import subprocess

# ruleid: agent.py-subprocess-shell
subprocess.run("unsafe", shell=True)

# ok: agent.py-subprocess-shell
subprocess.run(["safe", "argument"], shell=False)

# ruleid: agent.py-dynamic-eval
eval(user_input)

# ok: agent.py-dynamic-eval
eval("1 + 1")

# ruleid: agent.py-dynamic-eval
exec(user_input)

# ok: agent.py-dynamic-eval
exec("value = 1")
