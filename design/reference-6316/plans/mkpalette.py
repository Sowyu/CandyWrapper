"""Writes the 6316 capture plan for the palette (07) and the file picker (45) from 4928's states.
Usage: mkpalette.py <out.json> <environment-id> <thread-id> <host-name>
The thread is an empty one in a project named demo-repo with hello.py, notes.md and README.md. Both states
open it first, so the palette offers "New thread in demo-repo". The host name behind the blurred backdrop
becomes "Sandbox Mac" before the palette opens."""
import json, os, sys

out, environment, thread, host = sys.argv[1:5]
path = f"/{environment}/{thread}"
SCRUB = ("(()=>{const w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);"
         f"for(let t=w.nextNode();t;t=w.nextNode())t.nodeValue=t.nodeValue.split({json.dumps(host)}).join('Sandbox Mac')}})()")
plans = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../reference-4928/plans/")
states = [s for s in json.load(open(plans + "main.json"))["states"] if s["name"] in ("07-palette-default", "45-go-to-file")]
for s in states:
    s["path"] = path
    actions = [dict(a, path=path) if "path" in a else a for a in s["actions"]]
    opens = next(i for i, a in enumerate(actions) if a.get("meta"))
    s["actions"] = actions[:opens] + [{"js": SCRUB}, {"wait": 300}] + actions[opens:]
json.dump({"base": "http://127.0.0.1:47392", "width": 1100, "height": 780, "scale": 2, "themes": ["dark", "light"], "states": states},
          open(out, "w"), indent=1)
print(len(states), "states")
