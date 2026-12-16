"""Writes a 6316 capture plan from the 4928 settings states, pointed at the 6316 sandbox.
Usage: mkplan.py <out.json> <host-name> <account-name> <state prefix>...
Each state ends by replacing the host and account names in the page's text with "Sandbox Mac" and "user",
so no committed picture names the Mac that took it."""
import json, os, sys

out, host, account, prefixes = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
SCRUB = ("(()=>{let n=0;const w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);"
         f"for(let t=w.nextNode();t;t=w.nextNode()){{const v=t.nodeValue.split({json.dumps(host)}).join('Sandbox Mac').split({json.dumps(account)}).join('user');"
         "if(v!==t.nodeValue){t.nodeValue=v;n++}}return 'scrubbed '+n})()")
plans = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../reference-4928/plans/")
states = []
for name in ("main.json", "extras.json"):
    for s in json.load(open(plans + name))["states"]:
        if s["name"].split("-")[0] in prefixes:
            states.append(dict(s, path="/", actions=s["actions"] + [{"js": SCRUB, "log": True}, {"wait": 300}]))
plan = {"base": "http://127.0.0.1:47392", "width": 1100, "height": 780, "scale": 2, "themes": ["dark", "light"], "states": states}
json.dump(plan, open(out, "w"), indent=1)
print(len(states), "states:", " ".join(s["name"] for s in states))
