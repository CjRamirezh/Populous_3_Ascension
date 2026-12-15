#!/usr/bin/env python3
# Send Python to a running Blender through the community "blender-mcp" add-on's
# socket (port 9876, {"type":"execute_code"}). Usage:
#   tools/blender/bl_exec.py script.py      or      echo 'code' | tools/blender/bl_exec.py -
import socket, json, sys
code = sys.stdin.read() if len(sys.argv) < 2 or sys.argv[1] == "-" else open(sys.argv[1]).read()
s = socket.create_connection(("127.0.0.1", 9876), timeout=120)
s.sendall(json.dumps({"type": "execute_code", "params": {"code": code}}).encode())
buf = b""
while True:
    c = s.recv(1 << 16)
    if not c:
        break
    buf += c
    try:
        r = json.loads(buf); break
    except ValueError:
        pass
r = json.loads(buf)
if r.get("status") != "success":
    print("ERROR:", r.get("message", r)); sys.exit(1)
print(r["result"].get("result", ""), end="")
