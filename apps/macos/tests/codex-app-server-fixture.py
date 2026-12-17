#!/usr/bin/env python3
import json
import hashlib
import os
from pathlib import Path
import struct
import sys
import time
import zlib

if sys.argv[1:] == ["--version"]:
    print("codex-cli 1.0.0")
    sys.exit(0)
if sys.argv[1:] != ["app-server", "--listen", "stdio://"]:
    sys.exit(1)

probe = Path(os.environ["AIDLC_TEST_DISCOVERY_DIR"])
conversation = "native-codex-fixture"
workspace = None
artifact_stage = os.environ.get("AIDLC_PLANNING_ARTIFACTS")
portable_workflow = os.environ.get("AIDLC_TEST_PORTABLE_WORKFLOW") == "1"
artifact_review = False
import_review = False
upgrade_review = False
plan_review = False
pending_question_turn = None
question_count = 0
question_contract_path = os.environ.get("AIDLC_TEST_CODEX_QUESTION_CONTRACT")
question_contract = json.loads(Path(question_contract_path).read_text()) if question_contract_path else None
model_state = probe / "codex-context-model"
context_turn = probe / "codex-context-turn"

def emit(**message):
    print(json.dumps(message), flush=True)

def reply(request, **result):
    emit(id=request["id"], result=result)

def notify(method, **params):
    emit(method=method, params={"threadId": conversation, **params})

def item(method, turn, identity, kind, **fields):
    notify(method, turnId=turn, item={"id": identity, "type": kind, **fields})

def text(turn, identity, phase, content):
    item("item/started", turn, identity, "agentMessage", phase=phase, text="")
    notify("item/agentMessage/delta", turnId=turn, itemId=identity, delta=content)
    item("item/completed", turn, identity, "agentMessage", phase=phase, text=content)

def png(destination):
    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))
    header = struct.pack(">2I5B", 32, 32, 8, 2, 0, 0, 0)
    body = (b"\x00" + b"\xff\x7f\x70" * 32) * 32
    destination.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(body)) + chunk(b"IEND", b""))

def wait_for(name):
    deadline = time.monotonic() + 45
    while not (probe / name).exists() and time.monotonic() < deadline:
        time.sleep(0.05)

def workflow_turn(prompt):
    artifacts = Path(artifact_stage) if artifact_stage else workspace
    context, message = prompt.split("\n\nMensagem da pessoa:\n", 1)
    with (probe / "codex-workflow-turns").open("a") as turns:
        turns.write(message + "\n")
    assert "Confira" in context or "confira o andamento atual" in context
    if message == "Vamos revisar apenas o ambiente técnico.":
        assert (artifacts / "vision.md").exists()
        (artifacts / "tech-env.md").write_text("# Ambiente da fixture Codex\n")
        return "Ambiente preparado pelo Codex."
    if message.startswith("Vamos preparar"):
        skill = ".aidlc-interface/skills/working-backwards/SKILL.md"
        assert skill in context and (workspace / skill).is_file()
        (artifacts / "vision.md").write_text("# Visão da fixture Codex\n")
        return "Visão preparada pelo Codex."

    rule = ".aidlc/aidlc-rules/aws-aidlc-rules/core-workflow.md"
    assert rule in context and (workspace / rule).is_file()
    assert all(folder in context for folder in ("code/", "docs/", "tmp/", "aidlc-docs/"))
    for skill in ("excalidraw-diagrams", "html-wireframes"):
        path = f".aidlc-interface/skills/{skill}/SKILL.md"
        assert path in context and (workspace / path).is_file()
    state = artifacts / "aidlc-docs/aidlc-state.md"
    requirements = state.parent / "inception/requirements"
    requirements.mkdir(parents=True, exist_ok=True)
    questions = requirements / "requirement-verification-questions.md"
    if message.startswith(("Vamos usar vision.md", "Prepare o documento de perguntas")):
        questions.write_text("# Perguntas\n\n## Question 1\nQual é o público?\n\nA) Equipe interna\nB) Clientes\n\n[Answer]:\n")
        stage, status, answer = "Requirements Analysis - Questions", "Waiting for user answers", "Perguntas abertas pelo Codex."
    elif message.startswith("Preenchi os campos"):
        assert "[Answer]: A" in questions.read_text()
        (requirements / "requirements.md").write_text("# Requisitos da fixture\n")
        stage, status, answer = "Requirements Analysis - Formal Review", "Review required", "Revisão aberta pelo Codex."
    elif message.startswith("Aprovo explicitamente"):
        stage, status, answer = "Workflow Planning", "Ready to proceed", "Aprovação recebida pelo Codex."
    else:
        assert message.startswith("Confira o andamento atual")
        assert "Workflow Planning" in state.read_text()
        return "Etapa retomada pelo Codex."
    state.write_text("# AI-DLC State Tracking\n\n## Current Status\n"
                     f"- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: {stage}\n- **Status**: {status}\n")
    return answer

for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    params = request.get("params", {})
    if question_contract and request.get("id") == question_contract["request"]["id"]:
        with (probe / "native-question-rpcs.jsonl").open("a") as records:
            records.write(json.dumps(request) + "\n")
        assert pending_question_turn is not None and question_count == 0
        assert request["result"] == {"answers": {
            field: {"answers": [value]} for field, value in question_contract["response"]["values"].items()
        }}
        question_count += 1
        (probe / "native-question-response").write_text(str(question_count))
        text(pending_question_turn, "question-final", "final_answer", "PERGUNTA_NATIVA_AX_OK")
        notify("turn/completed", turn={"id": pending_question_turn, "status": "completed"})
        pending_question_turn = None
    elif method == "initialize":
        reply(request, userAgent="codex-app-server-fixture")
    elif method == "thread/start":
        workspace = Path(params["cwd"])
        artifact_review = params.get("sandbox") == "read-only" and not (workspace / ".aidlc-interface/resources.json").exists()
        import_review = artifact_review and (workspace / "aidlc-state.md").is_file()
        plan_review = artifact_review and (workspace / "plano-atual.md").is_file()
        upgrade_review = artifact_review and (workspace / "skill-local.md").is_file()
        if artifact_review:
            assert params["approvalPolicy"] == "never"
            if not import_review and not plan_review and not upgrade_review:
                assert (workspace / "aidlc-docs/inception/application-design/visual-review.json").is_file()
            assert not (workspace / "code").exists()
        (probe / "codex-workspace").write_text(str(workspace))
        reply(request, thread={"id": conversation, "cwd": str(workspace)}, model="fixture-model", reasoningEffort="medium")
    elif method == "thread/resume":
        assert params["threadId"] == conversation and params["excludeTurns"]
        workspace = Path((probe / "codex-workspace").read_text())
        hold_resume = probe / "codex-hold-resume"
        deadline = time.monotonic() + 20
        while hold_resume.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        if (probe / "codex-deny-resume").exists():
            emit(id=request["id"], error={"code": -32602, "message": "Sessão anterior indisponível"})
            continue
        (probe / "codex-resumed").touch()
        resumed_model = model_state.read_text() if model_state.exists() else "fixture-model"
        reply(request, thread={"id": conversation, "cwd": str(workspace)}, model=resumed_model,
              reasoningEffort="high" if resumed_model == "fixture-reasoning" else "medium")
    elif method == "thread/turns/list":
        assert params == {"threadId": conversation, "sortDirection": "desc", "limit": 1, "itemsView": "full"}
        entries = [{"id": context_turn.read_text(), "status": "completed", "itemsView": "full", "items": []}] if context_turn.exists() else []
        reply(request, data=entries)
    elif method == "skills/list":
        reply(request, data=[{"cwd": str(workspace), "skills": [
            {"name": "revisao-fixture", "description": "Skill anunciada pela fixture", "enabled": True,
             "path": str(workspace / "skills" / "revisao-fixture" / "SKILL.md")}
        ]}])
    elif method == "model/list":
        if params.get("cursor") == "next-models":
            reasoning = {"model": "fixture-reasoning", "displayName": "Codex Raciocínio",
                         "defaultReasoningEffort": "high", "supportedReasoningEfforts": [{"reasoningEffort": "high"}],
                         "serviceTiers": [{"id": "priority", "name": "Fast", "description": "Velocidade adicional"}]}
            additional = [{"model": f"extra-{i}", "displayName": f"Modelo auxiliar {i}"} for i in range(1, 7)]
            additional.append({"model": "long-name", "displayName": "Modelo de contexto estendido para análise de documentos e revisão de arquitetura distribuída"})
            reply(request, data=[reasoning, *additional])
        else:
            reply(request, data=[{"model": "fixture-model", "displayName": "Codex Fixture", "defaultReasoningEffort": "medium",
                                  "inputModalities": ["text", "image"],
                                  "supportedReasoningEfforts": [{"reasoningEffort": "medium"}]}], nextCursor="next-models")
    elif method == "turn/start":
        prompt = params["input"][0]["text"]
        log = probe / "codex-restore-turns"
        if "CONTINUIDADE da consulta anterior" in prompt or log.exists():
            with log.open("a") as out:
                out.write("turn/start\n")
        turn = str(request["id"])
        if artifact_stage or "Esta sessão auxilia em leitura" in prompt:
            assert params["sandboxPolicy"]["type"] == "externalSandbox"
        reply(request, turn={"id": turn})
        if prompt == "Exercite uma pergunta nativa":
            assert question_contract is not None
            with (probe / "native-question-prompts").open("a") as prompts:
                prompts.write(prompt + "\n")
            if os.environ.get("AIDLC_NATIVE_QUESTIONS") == "0":
                text(turn, "question-disabled", "final_answer", "PERGUNTA_NATIVA_DESABILITADA")
                notify("turn/completed", turn={"id": turn, "status": "completed"})
                continue
            question = question_contract["request"]
            pending_question_turn = turn
            emit(id=question["id"], method="item/tool/requestUserInput",
                 params={"threadId": conversation, "turnId": turn, "itemId": "form", "isBlocking": True,
                         "questions": [
                             {"id": field["id"], "header": field["header"], "question": field["prompt"],
                              "isOther": field["custom"], "options": field["options"]}
                             for field in question["fields"]
                         ]})
            continue
        if plan_review:
            assert "Revisão do plano de Construction" in prompt and not (workspace / "aidlc-docs").exists()
            context = json.loads(prompt.split("Conversa em JSON:\n", 1)[1])
            current = (workspace / "plano-atual.md").read_bytes()
            scope = context["scope"]
            assert hashlib.sha256(scope["document"].encode() + b"\x00" + current).hexdigest() == scope["revision"]
            assert scope["unit"] == "U3 Pedidos"
            if "objeto JSON" in prompt:
                assert any("O que cobre esta unidade?" in item["question"] for item in context["history"])
                summary = {"answer": "Incluí a conferência de devoluções na proposta.",
                           "plan": "# Plano revisado no chat da U3\n\n1. Validar pedidos.\n2. Conferir devoluções.\n"}
                text(turn, "final", "final_answer", json.dumps(summary))
            else:
                text(turn, "final", "final_answer", "A revisão atual trata a unidade de pedidos.")
        elif upgrade_review:
            assert "Review a project upgrade" in prompt and "skill-local.md" in prompt
            assert "Padrões internos da fixture" in (workspace / "skill-local.md").read_text()
            text(turn, "final", "final_answer", "Preserve os padrões internos da skill local.")
        elif import_review:
            assert "Adotar um projeto AI-DLC" in prompt
            summary = {"stateSource": "aidlc-state.md", "observations": [
                {"path": "aidlc-state.md", "text": "O estado histórico registra Construction."}
            ], "pending": []}
            text(turn, "final", "final_answer", json.dumps(summary))
        elif artifact_review:
            assert "Confira os artefatos de Inception" in prompt
            text(turn, "final", "final_answer", "Conferência concluída. O protótipo cobre RF-01.")
        elif "Leia a branch e o plano de teste no checkout" in prompt:
            branch = (workspace / ".git/HEAD").read_text().strip()
            plan = (workspace / "aidlc-docs/construction/plans/workspace-probe.md").read_text().strip()
            text(turn, "final", "final_answer", f"{branch} {plan}")
        elif portable_workflow and "Esta sessão auxilia em leitura" not in prompt:
            text(turn, "final", "final_answer", workflow_turn(prompt))
        elif "Gere um PNG" in prompt:
            notify("thread/tokenUsage/updated", turnId=turn, tokenUsage={"last": {"totalTokens": 9000},
                   "total": {"totalTokens": 88000}, "modelContextWindow": 10000})
            emit(method="thread/tokenUsage/updated", params={"threadId": "foreign", "turnId": turn,
                 "tokenUsage": {"last": {"totalTokens": 1}, "modelContextWindow": 10000}})
            text(turn, "progress", "commentary", "Preparando o PNG.")
            item("item/started", turn, "command", "commandExecution", status="inProgress", command="printf fixture")
            notify("item/commandExecution/outputDelta", turnId=turn, itemId="command", delta="fixture")
            item("item/completed", turn, "command", "commandExecution", status="completed", aggregatedOutput="fixture concluído", exitCode=0)
            item("item/started", turn, "image", "imageGeneration", status="in_progress")
            wait_for("codex-release-image")
            path = workspace / "fixture.png"
            png(path)
            item("item/completed", turn, "image", "imageGeneration", status="completed", savedPath=str(path))
            wait_for("codex-release-final")
            text(turn, "final", "final_answer", "IMAGEM_AX_OK")
        else:
            text(turn, "final", "final_answer", "CONTINUIDADE_AX_OK" if "CONTINUIDADE" in prompt else "RETOMADA_AX_OK")
        tracked = "Gere um PNG" in prompt or "Sem ferramentas, responda apenas CONTINUIDADE_AX_OK" in prompt
        if tracked:
            context_turn.write_text(turn)
            model_state.write_text(params["model"])
        notify("turn/completed", turn={"id": turn, "status": "completed"})
        if tracked and "CONTINUIDADE_AX_OK" in prompt:
            assert params["model"] == "fixture-reasoning" and params["effort"] == "high" and params["serviceTierForTurn"] == "default"
            notify("thread/tokenUsage/updated", turnId=turn, tokenUsage={"last": {"totalTokens": 4000},
                   "modelContextWindow": 10000})
