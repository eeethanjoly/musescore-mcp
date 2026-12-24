"""Liste lisible des tests : ce qui passe en une ligne, ce qui casse avec son message."""
import json, sys

def walk(node, path):
    kind, name = node.get("nodeType"), node.get("name", "")
    children = node.get("children", [])
    if kind == "Test Case":
        ok = node.get("result")
        print(f'{"✓" if ok == "Passed" else "✗" if ok == "Failed" else "–"} {path}{name} ({node.get("duration", "")})')
        messages(children, 1)
        return
    for c in children:
        walk(c, path + name + " / " if kind == "Test Suite" else path)

def messages(nodes, depth):
    for n in nodes:
        if n.get("nodeType") in ("Failure Message", "Runtime Warning", "Arguments", "Repetition", "Device") and n.get("result") != "Passed":
            print("    " * depth + n.get("name", ""))
        messages(n.get("children", []), depth + 1)

try:
    for n in json.load(open(sys.argv[1])).get("testNodes", []): walk(n, "")
except Exception as e:
    print("Résultats illisibles :", e)
