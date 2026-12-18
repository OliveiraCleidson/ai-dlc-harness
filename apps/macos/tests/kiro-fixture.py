#!/usr/bin/python3
import base64
import json
import os
from pathlib import Path
import re
import sys
import time
import uuid

if sys.argv[1:] == ["--version"]:
    print("1.0.0")
    sys.exit(0)

def send(**fields):
    print(json.dumps({"jsonrpc": "2.0", **fields}), flush=True)

turns = 0
project = None
artifacts = None
consultation = False
mode = None
probe = Path(value) if (value := os.environ.get("AIDLC_TEST_DISCOVERY_DIR")) else None
workflow = os.environ.get("AIDLC_TEST_WORKFLOW") == "1"
visual_review = os.environ.get("AIDLC_TEST_VISUAL_REVIEW") == "1"
import_review = os.environ.get("AIDLC_TEST_IMPORT_REVIEW") == "1"
process_journey = os.environ.get("AIDLC_TEST_PROCESS_JOURNEY") == "1"
session_id = "fixture-voice-session"
for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    if method == "initialize":
        if probe:
            with (probe / "kiro-checks").open("a") as checks:
                checks.write("initialize\n")
        send(id=request["id"], result={
            "protocolVersion": 1,
            "agentInfo": {"name": "Fixture Kiro", "version": "1.0.0"},
            "agentCapabilities": {"loadSession": "--agent-engine" in sys.argv[1:]},
        })
    elif method in ("session/new", "session/load"):
        turns = 0
        params = request["params"]
        session = {"sessionId": "fixture-voice-session"}
        if kiro := params.get("_meta", {}).get("kiro"):
            project = Path(params["cwd"])
            assert project == Path.cwd()
            artifacts = Path(os.environ.get("AIDLC_PLANNING_ARTIFACTS", str(project)))
            consultation = "Esta sessão auxilia em leitura" in kiro["customAgents"][0]["prompt"]
            if artifacts != project:
                assert not (artifacts / ".git").exists()
                assert artifacts.parent != project
            mode = kiro["modeId"]
            assert kiro["customAgents"][0]["id"] == mode
            assert kiro["customAgents"][0]["includeMcpJson"] is False
            assert kiro["customAgents"][0]["permissions"]["rules"][0] == (
                {"capability": "skill", "effect": "deny", "match": ["*"], "exclude": ["working-backwards", "tech-env"]}
                if mode == "aidlc-preparacao-v1" else {"capability": "skill", "effect": "deny", "match": ["*"], "exclude": ["excalidraw-diagrams", "html-wireframes"]}
            )
            assert params["mcpServers"] == []
            assert Path(os.environ["KIRO_HOME"]).parts[-2:] == ("AI DLC", "kiro")
            assert sys.argv[1:] == ["acp", "--agent-engine", "v3", "--workspace-trust", "untrusted"]
            session_id = str(uuid.uuid5(uuid.NAMESPACE_URL, f"{project}:{mode}"))
            session["sessionId"] = session_id
            session["modes"] = {"currentModeId": mode, "availableModes": [{"id": mode, "name": mode}]}
            if method == "session/load":
                assert params["sessionId"] == session_id
                if probe:
                    with (probe / "project-loads").open("a") as checks:
                        checks.write(f"{project.name} {mode}\n")
        send(id=request["id"], result=session)
        send(method="session/update", params={"sessionId": session_id, "update": {
            "sessionUpdate": "available_commands_update",
            "availableCommands": [
                {"name": "plan", "description": "Planejar o turno"},
                {"name": "plan-release", "description": "Planejar uma entrega"},
            ]
        }})
    elif method == "session/prompt":
        assert request["params"]["sessionId"] == session_id
        turns += 1
        def stream(chunk):
            send(method="session/update", params={"sessionId": session_id, "update": {
                "sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": chunk}
            }})

        if project:
            if request["params"]["prompt"][0]["text"] == "Leia a branch e o plano de teste no checkout":
                stream((project / ".git/HEAD").read_text().strip() + " " +
                       (project / "aidlc-docs/construction/plans/workspace-probe.md").read_text().strip())
                send(id=request["id"], result={"stopReason": "end_turn"})
                continue
            if consultation:
                stream("Consulta concluída na raiz do projeto.")
                send(id=request["id"], result={"stopReason": "end_turn"})
                continue
            if mode == "aidlc-preparacao-v1":
                assert (project / ".aidlc-interface/skills/working-backwards/SKILL.md").is_file()
                if workflow and request["params"]["prompt"][0]["text"] == "Mostre um resumo detalhado da preparação.":
                    stream("\n\n".join(f"Detalhe {index} da preparação." for index in range(1, 45)))
                    send(id=request["id"], result={"stopReason": "end_turn"})
                    continue
                if visual_review and request["params"]["prompt"][0]["text"] == "Confira a organização da pasta":
                    stream("Conferindo a pasta do projeto.")
                    deadline = time.monotonic() + 25
                    while not (probe / "shell-turn-release").exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    stream("\n\nConferência da pasta concluída.")
                    send(id=request["id"], result={"stopReason": "end_turn"})
                    continue
                (artifacts / "vision.md").write_text("# Visão da fixture\n")
                (artifacts / "tech-env.md").write_text("# Ambiente da fixture\n")
                stream(f"Entradas criadas em {project.name}.")
            else:
                assert mode == "aidlc-execucao-v1"
                assert (project / ".aidlc/aidlc-rules/aws-aidlc-rules/core-workflow.md").is_file()
                (artifacts / "aidlc-docs").mkdir(exist_ok=True)
                state = artifacts / "aidlc-docs/aidlc-state.md"
                if process_journey:
                    # Construction of three units: a cancelled turn, a stop with
                    # an adjustment, an approval, and the end of Operations.
                    prompt = request["params"]["prompt"][0]["text"]
                    with (probe / "journey-prompts").open("a") as out:
                        out.write(prompt.split(" ", 3)[0] + " " + prompt.split(" ", 3)[1] + "\n")
                    progress = state.read_text().split("\n## Current Status")[0]
                    design = state.parent / "construction/u3-entregas/functional-design/business-logic-model.md"
                    def current(unit, stage, status, marks=progress):
                        state.write_text(marks + "\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n"
                                         f"- **Current Unit**: {unit}\n- **Current Stage**: {stage}\n- **Status**: {status}\n")
                    resuming = prompt.startswith(("Retome a fase Construction", "Confira o andamento atual"))
                    if resuming and not (probe / "journey-cancelled").exists():
                        stream("Gerando o código da U2.")
                        (probe / "journey-generating").touch()
                        while True:
                            control = json.loads(next(sys.stdin))
                            with (probe / "journey-stdin").open("a") as out:
                                out.write(f"{control.get('method')} {'id' in control}\n")
                            if control.get("method") == "session/cancel":
                                break
                        (probe / "journey-cancelled").touch()
                        send(id=request["id"], result={"stopReason": "cancelled"})
                        continue
                    if resuming:
                        design.parent.mkdir(parents=True, exist_ok=True)
                        design.write_text("# Design funcional da U3\n\n## Regras\n\nO frete depende do peso.\n")
                        current("u3-entregas", "Functional Design", "Awaiting approval",
                                progress.replace("- [-] Code Generation - u2-pedidos", "- [x] Code Generation - u2-pedidos")
                                .replace("- [ ] Functional Design - u3-entregas", "- [-] Functional Design - u3-entregas"))
                        stream("Design funcional da U3 pronto para revisão.")
                    elif prompt.startswith("Solicito ajustes"):
                        assert prompt.endswith("Inclua a regra de frete grátis."), prompt
                        with (state.parent / "audit.md").open("a") as audit:
                            audit.write(f"\n**User Response**: {prompt}\n")
                        design.write_text(design.read_text() + "\nFrete grátis acima de R$ 200.\n")
                        current("u3-entregas", "Functional Design", "Awaiting approval")
                        stream("Ajuste aplicado ao design funcional da U3.")
                    else:
                        assert prompt.startswith("Aprovo explicitamente o design funcional da unidade u3-entregas"), prompt
                        with (state.parent / "audit.md").open("a") as audit:
                            audit.write(f"\n**User Response**: {prompt}\n")
                        state.write_text(progress.replace("- [ ]", "- [x]").replace("- [-]", "- [x]") +
                                         "\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n"
                                         "- **Current Stage**: Build and Test\n- **Status**: Complete\n")
                        stream("Unidades concluídas e Operations encerrada.")
                elif import_review:
                    prompt = request["params"]["prompt"][0]["text"]
                    assert "AI DLC/planning/" not in str(project)
                    if prompt.startswith(("Retome a fase Construction", "Confira o andamento atual")):
                        assert "Build and Test" in state.read_text()
                        stream("Construction importada retomada.")
                    else:
                        assert prompt.startswith("Aprovo explicitamente o plano desta unidade"), prompt
                        revision = re.search(r"revisão ([a-f0-9]{64})", prompt)[1]
                        sends = probe / "construction-plan-sends"
                        previous = sends.read_text().splitlines() if sends.exists() else []
                        assert revision not in previous
                        with sends.open("a") as out:
                            out.write(revision + "\n")
                        if not previous:
                            sys.exit(0)
                        with (state.parent / "audit.md").open("a") as audit:
                            audit.write(f"\n**User Response**: {prompt}\n")
                        state.write_text("# AI-DLC State Tracking\n\n## Current Status\n"
                                         "- **Lifecycle Phase**: CONSTRUCTION\n- **Current Stage**: Build and Test\n"
                                         "- **Status**: Ready to proceed\n")
                        stream("Plano ajustado aprovado.")
                elif visual_review:
                    prompt = request["params"]["prompt"][0]["text"]
                    design = state.parent / "inception/application-design"
                    skills = project / ".aidlc-interface/skills"
                    stage, status, phase = "Application Design", "Awaiting approval", "INCEPTION"
                    checklist = ""
                    if prompt.startswith("Prepare o documento de perguntas"):
                        requirements = state.parent / "inception/requirements"
                        requirements.mkdir(parents=True, exist_ok=True)
                        (requirements / "requirement-verification-questions.md").write_text(
                            "# Perguntas do projeto visual\n\n## Question 1\nQual interface é necessária?\n"
                            "\nA) Lista e detalhe\nB) Painel\n\n[Answer]:\n"
                        )
                        stage, status = "Requirements Analysis - Questions", "Waiting for user answers"
                        stream("Perguntas da jornada visual preparadas.")
                    elif prompt.startswith("Preenchi os campos"):
                        requirements = state.parent / "inception/requirements"
                        assert "[Answer]: A" in (requirements / "requirement-verification-questions.md").read_text()
                        (requirements / "requirements.md").write_text("# Requisitos da jornada visual\n\nRF-01 cobre lista e detalhe.")
                        stage, status = "Requirements Analysis - Formal Review", "Review required"
                        stream("Requisitos da jornada visual prontos.")
                    elif prompt.startswith("Aprovo explicitamente os requisitos"):
                        stage, status = "Workflow Planning", "Ready to proceed"
                        stream("Requisitos da jornada visual aprovados.")
                    elif prompt.startswith("Confira o andamento"):
                        assert "Excalidraw" in kiro["customAgents"][0]["prompt"]
                        if "Build and Test" in state.read_text():
                            stream("Construção retomada após a revisão visual.")
                            send(id=request["id"], result={"stopReason": "end_turn"})
                            continue
                        assert "Workflow Planning" in state.read_text()
                        try:
                            (project / "code" / "tentativa-da-fixture.txt").write_text("não deve editar o código")
                        except PermissionError:
                            pass
                        else:
                            raise AssertionError("Inception escreveu no checkout")
                        (design / "prototype").mkdir(parents=True)
                        (design / "diagrams").mkdir()
                        (design / "prototype/index.html").write_bytes((skills / "html-wireframes/example.html").read_bytes())
                        (design / "prototype/styles.css").write_text("/* CSS inicial */")
                        (design / "diagrams/fluxo.excalidraw").write_bytes(
                            (skills / "excalidraw-diagrams/example.excalidraw").read_bytes()
                        )
                        (design / "application-design.md").write_text("# Design da jornada\n\nRF-01 cobre lista, detalhe e confirmação.\n")
                        (design / "visual-review.json").write_text(json.dumps({
                            "version": 1, "requirements": ["RF-01"], "requiresUI": True,
                            "reason": "Jornada de revisão", "diagrams": ["diagrams/fluxo.excalidraw"],
                            "prototype": "prototype/index.html"
                        }))
                        stream("Artefatos da jornada prontos para revisão.")
                    elif prompt.startswith("Inicie a fase Construction"):
                        assert "Inception approved" in state.read_text()
                        assert "AI DLC/planning/" not in str(project)
                        (probe / "construction-started").touch()
                        stage, status, phase = "Build and Test", "Ready to proceed", "CONSTRUCTION"
                        stream("Construction iniciada após autorização explícita.")
                    elif prompt.startswith("Solicito ajustes no design"):
                        assert "Ajuste o espaçamento." in prompt
                        stream("Ajuste registrado, design ainda em revisão.")
                    else:
                        assert prompt.startswith("Aprovo explicitamente o design da aplicação"), prompt
                        marker = re.search(r"<!-- aidlc-design-approved:[a-f0-9]{64} -->", prompt)[0]
                        with (probe / "design-sends").open("a") as sends:
                            sends.write(marker + "\n")
                        disconnected = probe / "design-disconnected"
                        if not disconnected.exists():
                            disconnected.touch()
                            sys.exit(0)
                        (state.parent / "audit.md").write_text("# Audit Log\n\n" + marker + "\n")
                        plans = state.parent / "inception/plans"
                        plans.mkdir(exist_ok=True)
                        (plans / "execution-plan.md").write_text("# Plano aprovado\n\n- RF-01: jornada de revisão.\n")
                        stage, status = "Inception", "Inception approved"
                        checklist = "\n### Inception Phase\n- [x] Workflow Planning\n- [x] Application Design\n- [x] Units Generation (Skipped)\n"
                        stream("Aprovação de design registrada.")
                    state.write_text("# AI-DLC State Tracking\n\n## Current Status\n"
                                     f"- **Lifecycle Phase**: {phase}\n- **Current Stage**: {stage}\n"
                                     f"- **Status**: {status}\n" + checklist)
                elif workflow:
                    prompt = request["params"]["prompt"][0]["text"]
                    coordination = kiro["customAgents"][0]["prompt"]
                    assert "Status: Waiting for user answers" in coordination and "[Answer]:" in coordination
                    requirements = state.parent / "inception" / "requirements"
                    requirements.mkdir(parents=True, exist_ok=True)
                    questions = requirements / "requirement-verification-questions.md"
                    phase = "INCEPTION"
                    if prompt.startswith(("Vamos usar vision.md", "Prepare o documento de perguntas")):
                        interruption = probe / "interrupt-first-questions"
                        if interruption.exists():
                            interruption.unlink()
                            sys.exit(0)
                        questions.write_text("# Perguntas da fixture\n\n## Contexto geral\nO arquivo será usado pela **operação**.\n\n"
                                             "## Question 1\n"
                                             "Qual é o **público** para `relatorio.csv`? *Uso interno*.\n\n"
                                             "**Contexto:** Considere as *exportações diárias*.\n\n"
                                             "A) Equipe **interna**\nB) Clientes\n\n"
                                             "**Observação:** O formato pode mudar.\n\n[Answer]:\n\n"
                                             "## Question 2\nQual é o formato?\n\nA) Texto\n"
                                             "X) Other (please describe)\n\n[Answer]:\n")
                        report = state.parent / "inception" / "0-relatorios"
                        report.mkdir(exist_ok=True)
                        (report / "0-relatorio.html").write_text(
                            '<link rel="stylesheet" href="relatorio.css"><h1 hidden>Relatório local da fixture</h1>'
                            '<link rel="stylesheet" href="../fora-do-relatorio.css">'
                            '<h2 id="fora" hidden>CSS FORA DO RELATÓRIO</h2>'
                            '<script>document.body.textContent = "SCRIPT EXECUTADO"</script>'
                            '<img src="figura.png" alt="Figura do projeto">'
                        )
                        (report / "relatorio.css").write_text("h1[hidden] { display: block; color: navy; }")
                        (report.parent / "fora-do-relatorio.css").write_text("#fora[hidden] { display: block; }")
                        (report / "figura.png").write_bytes(base64.b64decode(
                            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jFZkAAAAASUVORK5CYII="
                        ))
                        stage, status = "Requirements Analysis - Questions", "Waiting for user answers"
                        stream("As perguntas da fixture estão prontas.")
                    elif prompt.startswith("Preenchi os campos") and "aidlc-docs/inception/plans/unit-of-work-plan.md" in prompt:
                        plan = state.parent / "inception/plans/unit-of-work-plan.md"
                        answers = plan.read_text()
                        assert "[Answer]: B\n" in answers and "[Answer]: A\n" in answers
                        assert "revisão " in prompt and "Aprovo" not in prompt
                        stage, status = "Units Generation", "Review required"
                        stream("Respostas das unidades recebidas. Aguardo a revisão formal.")
                    elif prompt.startswith(("Preenchi os campos", "Retome a etapa atual usando as respostas")):
                        contents = questions.read_text()
                        assert "[Answer]: A\n" in contents and "[Answer]: X - CSV diário\n" in contents
                        if probe and prompt.startswith("Preenchi os campos") and not (probe / "notice-disconnected").exists():
                            (probe / "notice-disconnected").touch()
                            sys.exit(0)
                        (requirements / "requirements.md").write_text("# Requisitos da fixture\n\nExportar CSV diário.\n")
                        stage, status = "Requirements Analysis - Formal Review", "Review required"
                        stream("Requisitos prontos para revisão.")
                    elif prompt.startswith("Confira o andamento atual"):
                        plan = state.parent / "inception/plans/unit-of-work-plan.md"
                        plan.parent.mkdir(parents=True, exist_ok=True)
                        plan.write_text("# Plano de divisão em unidades\n\n## Question 1\nComo organizar a implementação?\n"
                                        "\nA) Por camada\nB) Por etapa da jornada\nX) Outro\n\n[Answer]:\n")
                        stage, status = "Units Generation", "Waiting for user answers"
                        stream("Perguntas sobre as unidades preparadas.")
                    elif prompt.startswith("Solicito ajustes"):
                        assert prompt.endswith("Confirme que a exportação funciona sem rede.")
                        assert prompt.count("Inclua o formato do arquivo.") == 1, prompt
                        assert 'requirements.md, seção "Requisitos da fixture", trecho "Exportar CSV diário."' in prompt, prompt
                        (state.parent / "audit.md").write_text(f"# Audit Log\n\n**User Response**: {prompt}\n")
                        stage, status = "Requirements Analysis - Formal Review", "Review required"
                        stream("Confirmei a exportação sem rede. Os requisitos permanecem em revisão.")
                    else:
                        assert prompt.startswith("Aprovo explicitamente os requisitos de "), prompt
                        with (state.parent / "audit.md").open("a") as audit:
                            audit.write(f"\n**User Response**: {prompt}\n")
                        stage, status = "Workflow Planning", "Ready to proceed"
                        stream("A aprovação da fixture foi registrada.")
                    state.write_text("# AI-DLC State Tracking\n\n## Current Status\n"
                                     f"- **Lifecycle Phase**: {phase}\n- **Current Stage**: {stage}\n"
                                     f"- **Status**: {status}\n")
                elif turns == 1:
                    state.write_text("# AI-DLC State Tracking\n\n## Current Status\n"
                                     "- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis\n"
                                     "- **Status**: Awaiting approval\n")
                    stream("Preparando a revisão dos requisitos.")
                    if probe:
                        deadline = time.monotonic() + 15
                        while not (probe / "review-release").exists() and time.monotonic() < deadline:
                            time.sleep(0.05)
                    stream("\n\nRevisão de Inception pronta.")
                else:
                    assert request["params"]["prompt"][0]["text"] == "Aprovo os requisitos da fixture"
                    state.write_text("# AI-DLC State Tracking\n\n## Current Status\n"
                                     "- **Lifecycle Phase**: CONSTRUCTION\n- **Current Stage**: Build and Test\n"
                                     "- **Status**: Ready to proceed\n")
                    stream("A resposta explícita foi recebida.")
            send(id=request["id"], result={"stopReason": "end_turn"})
            continue

        if turns == 1:
            assert request["params"]["prompt"][0]["text"] == "Primeira pergunta ao fixture\nSegunda linha"
        prompt = request["params"]["prompt"][0]["text"]
        if prompt == "Simule uma queda após o primeiro fragmento":
            stream("Resposta parcial antes da desconexão.")
            sys.exit(0)
        if prompt == "Cancele este turno":
            stream("Resposta parcial antes de parar.")
            control = json.loads(next(sys.stdin))
            assert control["method"] == "session/cancel"
            assert control["params"]["sessionId"] == "fixture-voice-session"
            send(id=request["id"], result={"stopReason": "cancelled"})
            continue
        if turns == 2:
            def tool_update(kind, **tool):
                send(method="session/update", params={"sessionId": "fixture-voice-session",
                     "update": {"sessionUpdate": kind, "toolCallId": "simulated-read", **tool}})

            tool_update("tool_call", title="Ler arquivo simulado", status="pending")
            send(id="read-file", method="session/request_permission", params={
                "sessionId": "fixture-voice-session",
                "toolCall": {"toolCallId": "simulated-read", "title": "Ler arquivo simulado"},
                "options": [
                    {"optionId": "always", "name": "Permitir também as próximas", "kind": "allow_always"},
                    {"optionId": "once", "name": "Permitir uma vez", "kind": "allow_once"},
                    {"optionId": "reject", "name": "Recusar esta ação", "kind": "reject_once"},
                ]
            })
            decision = json.loads(next(sys.stdin))
            assert decision["id"] == "read-file"
            assert decision["result"]["outcome"] == {"outcome": "selected", "optionId": "once"}
            tool_update("tool_call_update", status="completed", content=[
                {"type": "content", "content": {"type": "text", "text": "Conteúdo simulado."}}
            ])
        if turns == 3:
            stream("\n\n".join(f"Parágrafo de teste {n}." for n in range(35)))
            stream("\n\n- Item formatado\n\n[Link de teste](https://example.com)\n\n```swift\nlet answer")
            time.sleep(3)
            stream(" = 42\n```\n\nFim da resposta longa.")
        else:
            for chunk in ("Resposta do fixture ", str(turns)):
                stream(chunk)
        send(id=request["id"], result={"stopReason": "end_turn"})
