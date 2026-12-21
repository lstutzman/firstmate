"""Run an officer executable or test stdin with a fixture for Linear GraphQL."""
import io
import json
import pathlib
import runpy
import sys
import urllib.request
import urllib.response

root = pathlib.Path(sys.argv[1])
urlopen = urllib.request.urlopen


def fetch(request, *args, **kwargs):
    if getattr(request, "full_url", None) != "https://api.linear.app/graphql":
        return urlopen(request, *args, **kwargs)
    assert request.get_header("Authorization") == "fixture"
    body = json.loads(request.data)
    with (root / "linear-reads").open("a") as log:
        log.write(json.dumps(body) + "\n")
    data = {}
    if "OfficerLinkedPr" in body["query"]:
        path = root / "linear-pr-links.json"
        links = json.loads(path.read_text()) if path.exists() else {}
        data["issue"] = {"attachments": {"nodes": links.get(body["variables"]["id"], [])}}
    if "issues(" in body["query"]:
        path = root / "linear-issues.json"
        data["issues"] = {"nodes": json.loads(path.read_text()) if path.exists() else [],
                          "pageInfo": {"hasNextPage": False}}
    if "teams(" in body["query"]:
        path = root / "linear-teams.json"
        data["teams"] = {"nodes": json.loads(path.read_text()) if path.exists() else [
            {"key": "PC", "issueEstimationType": "fibonacci", "defaultIssueState": {"name": "Todo", "type": "unstarted"}},
            {"key": "FLEET", "issueEstimationType": "notUsed", "defaultIssueState": {"name": "Todo", "type": "unstarted"}}]}
    return urllib.response.addinfourl(io.BytesIO(json.dumps({"data": data}).encode()), {}, request.full_url, 200)


urllib.request.urlopen = fetch
sys.argv = sys.argv[3:]
if sys.argv[0] == "-":
    exec(compile(sys.stdin.read(), "<stdin>", "exec"), {"__name__": "__main__"})
else:
    runpy.run_path(sys.argv[0], run_name="__main__")
