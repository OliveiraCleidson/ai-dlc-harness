"""Local stdio service for the synthetic Presentation Lab."""

import json
from pathlib import Path
import re
import subprocess
import sys


MAX_LINE = 16_384
ROOT = Path(__file__).resolve().parent.parent
TOKEN = re.compile(r"[a-z][a-z0-9]*(?:[.\-][a-z0-9]+)*")
RUN_ID = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
VERSION = "2025-11-25"
ID = {"type": "string", "maxLength": 72}
WIDTH = {"enum": [340, 680]}
THEME = {"enum": ["light", "dark"]}
RUN = {"type": "string", "maxLength": 36}
TOOLS = {
    "list_scenarios": ("List synthetic scenarios.", {"filter": ID}, []),
    "inspect_scenario": ("Inspect one versioned input.", {"scenario": ID}, ["scenario"]),
    "capture_scenario": ("Capture a single synthetic profile.", {"scenario": ID, "width": WIDTH, "theme": THEME},
                         ["scenario", "width", "theme"]),
    "compare_captures": ("Compare two local Lab runs.",
                         {"scenario": ID, "width": WIDTH, "theme": THEME, "reference": RUN, "candidate": RUN},
                         ["scenario", "width", "theme", "reference", "candidate"]),
    "replay_scenario": ("Reconstruct the interruption scenario through a step.",
                        {"step": {"type": "integer", "minimum": 0, "maximum": 8}}, []),
}


def catalog():
    return [{"name": name, "description": summary,
             "inputSchema": {"type": "object", "properties": fields, "required": required,
                             "additionalProperties": False},
             "annotations": {"readOnlyHint": name in ("list_scenarios", "inspect_scenario", "replay_scenario"),
                             "openWorldHint": False}}
            for name, (summary, fields, required) in TOOLS.items()]


def tool_args(name, args):
    if name not in TOOLS or not isinstance(args, dict):
        raise ValueError("Unknown tool or invalid arguments")
    _, fields, required = TOOLS[name]
    if args.keys() - fields.keys() or any(key not in args for key in required):
        raise ValueError("Unexpected or missing arguments")
    for key, value in args.items():
        if key in ("scenario", "filter") and not (
            isinstance(value, str) and len(value) <= 72 and TOKEN.fullmatch(value)
        ):
            raise ValueError("Invalid scenario selector")
        if key in ("reference", "candidate") and not (isinstance(value, str) and RUN_ID.fullmatch(value)):
            raise ValueError("Invalid execution identifier")
        if key == "width" and (type(value) is not int or value not in (340, 680)):
            raise ValueError("Invalid width")
        if key == "theme" and value not in ("light", "dark"):
            raise ValueError("Invalid theme")
        if key == "step" and (type(value) is not int or not 0 <= value <= 8):
            raise ValueError("Invalid step")
    if name in ("list_scenarios", "inspect_scenario"):
        return ["list"] + ([args["scenario"]] if name == "inspect_scenario" else [args["filter"]] if "filter" in args else [])
    if name == "replay_scenario":
        return ["replay", "--step", str(args.get("step", 8))]
    if "." not in args["scenario"]:
        raise ValueError("A single scenario ID is required")
    profile = [args["scenario"], "--width", str(args["width"]), "--theme", args["theme"]]
    if name == "capture_scenario":
        return ["capture", *profile]
    return ["diff", args["reference"], args["candidate"], *profile]


def call(binary, name, args):
    command = tool_args(name, args)
    child = subprocess.run([binary, *command, "--json"], cwd=ROOT, text=True,
                           capture_output=True, timeout=35, check=False)
    if len(child.stdout) > 262_144:
        raise ValueError("Lab response exceeded its limit")
    try:
        data = json.loads(child.stdout)
    except json.JSONDecodeError:
        raise ValueError("Lab returned an invalid report") from None
    if name == "inspect_scenario" and child.returncode == 0:
        if len(data) != 1 or data[0]["id"] != args["scenario"]:
            raise ValueError("A single scenario ID is required")
        data = data[0]
    if isinstance(data, dict) and "runID" in data:
        data = {key: data[key] for key in ("version", "runID", "status", "cases", "durationMilliseconds") if key in data}
        data["report"] = f".build/presentation/{data['runID']}/result.json"
    return {"content": [{"type": "text", "text": json.dumps(data, ensure_ascii=False)}],
            "isError": child.returncode != 0}


def serve(binary):
    initialized = False
    ready = False
    costly_calls = 0
    for _ in range(200):
        line = sys.stdin.buffer.readline(MAX_LINE + 1)
        if not line:
            return
        if len(line) > MAX_LINE:
            write(None, error=(-32600, "Message exceeds the size limit"))
            return
        try:
            request = json.loads(line)
        except (ValueError, RecursionError):
            write(None, error=(-32700, "Invalid JSON"))
            continue
        if not isinstance(request, dict) or request.get("jsonrpc") != "2.0":
            write(None, error=(-32600, "Invalid request"))
            continue
        request_id = request.get("id")
        if request_id is not None and type(request_id) not in (str, int):
            write(None, error=(-32600, "Invalid request ID"))
            continue
        method = request.get("method")
        params = request.get("params", {})
        if method == "notifications/initialized" and request_id is None:
            ready = initialized
            continue
        if request_id is None:
            continue
        if method == "ping":
            write(request_id, {})
        elif method == "initialize" and not initialized and isinstance(params, dict):
            requested = params.get("protocolVersion")
            version = requested if requested in (VERSION, "2025-06-18", "2025-03-26", "2024-11-05") else VERSION
            write(request_id, {"protocolVersion": version, "capabilities": {"tools": {}},
                               "serverInfo": {"name": "presentation-lab", "version": "1.0.0"}})
            initialized = True
        elif not ready:
            write(request_id, error=(-32000, "Complete MCP initialization first"))
        elif method == "tools/list":
            write(request_id, {"tools": catalog()})
        elif method == "tools/call":
            try:
                if not isinstance(params, dict) or not isinstance(params.get("name"), str):
                    raise ValueError("Invalid tool parameters")
                name = params["name"]
                if name in ("capture_scenario", "compare_captures"):
                    costly_calls += 1
                    if costly_calls > 16:
                        raise ValueError("Graphical execution budget exhausted for this connection")
                write(request_id, call(binary, name, params.get("arguments", {})))
            except ValueError as error:
                write(request_id, error=(-32602, str(error)))
            except subprocess.TimeoutExpired:
                write(request_id, error=(-32001, "Lab execution timed out"))
        else:
            write(request_id, error=(-32601, "Method unavailable"))


def write(request_id, result=None, error=None):
    reply = {"jsonrpc": "2.0", "id": request_id}
    if error is None:
        reply["result"] = result
    else:
        reply["error"] = {"code": error[0], "message": error[1]}
    print(json.dumps(reply, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    serve(sys.argv[1])
