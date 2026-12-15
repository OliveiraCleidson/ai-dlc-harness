# Orquestração de múltiplos agentes no Orca

**Sim. Um agente pode coordenar outras sessões e delegar trabalho pela CLI `orca orchestration`.** O Orca oferece workers supervisionados, identidade por tentativa, dependências entre tarefas, caixa de mensagens persistente, recuperação e controle de ciclo de vida. No fluxo público atual, **o agente coordenador decide o plano, a colocação e o momento de iniciar cada worker**. O runtime valida a decisão, executa o dispatch e acompanha seu resultado. Um Run agrupa o trabalho e dá endereço à caixa de entrada. [Documentação de orquestração][official] · [Guia embutido da skill][bundled-guide] · [RPC de criação do Run][run-rpc] · [RPC de início do worker][worker-rpc]

Análise estática do clone local `orca/` no commit `7f3c8e2a6e599b2986adc08bf8079fd635db6651`. Os links de código fixam essa revisão. A arquitetura e as transições foram conferidas no código e nos contratos da CLI. Nenhum worker foi lançado e nenhuma dependência foi instalada nesta análise.

## Arquitetura e responsabilidades

```mermaid
flowchart LR
    U["Pessoa"] --> C["Agente coordenador"]
    C --> CLI["orca orchestration"]
    CLI --> RPC["RPC do runtime Orca"]
    RPC --> O["Identidade, autorização e recibos"]
    O --> S["SQLite: Runs, Tasks, Dispatches e Mail"]
    O --> L["Colocação e início do worker"]
    L --> T["Sessão de terminal: PTY e CLI do agente"]
    L --> H["Sessão de chat: adaptador do provedor"]
    T --> M["worker_done, ask e escalation pela CLI"]
    H --> M
    M --> RPC
    S --> N["Entrega da caixa de mensagens"]
    N --> C
    S --> V["Worker Dock e inspeção pela CLI"]
    L --> R["Runtime Orca pareado, quando selecionado"]
```

| Entidade | Responsabilidade |
| --- | --- |
| **Run** | Identidade durável do conjunto de trabalho e da caixa de entrada do coordenador. Guarda o vínculo do consumidor e sua geração. |
| **Task** | Especificação de trabalho com título, dependências e, quando aplicável, tarefa pai. Mantém o estado e o resultado do trabalho. |
| **Dispatch** | Uma tentativa de uma Task, com worker atribuído e evidência de identidade. Um retry pode manter a Task e criar outra tentativa. |
| **Worker** | Sessão que executa o Dispatch, em terminal ou chat estruturado. Seu estado de processo e prontidão tem registro próprio. |
| **Message / Delivery** | Mensagem durável, como relatório, pergunta ou escalonamento. O registro de entrega permite reservar, confirmar ou invalidar a entrega sob a geração de consumidor correta. |
| **Decision gate** | Decisão registrada que bloqueia uma Task. Quando resolvida, a Task volta para `pending` ou `ready`, conforme suas dependências. |

[Tipos das entidades][records] · [Schema de Runs, mail e workers][core-schema] · [Schema de Tasks, Dispatches e gates][graph-schema] · [Criação e resolução de gate][gate-store]

```mermaid
classDiagram
    class Run {
        objective
        coordinator
        consumerGeneration
    }
    class Task {
        spec
        status
        deps
    }
    class Dispatch {
        assignee
        processIdentity
        status
    }
    class Worker {
        surface
        workspace
        stage
        state
    }
    class Message {
        type
        sender
        recipient
    }
    class Delivery {
        consumerGeneration
        status
    }
    class DecisionGate {
        question
        resolution
    }

    Run "1" o-- "*" Task : escopo
    Task ..> Task : depende de
    Task "1" o-- "*" Dispatch : tentativas
    Dispatch --> Worker : atribuição da tentativa
    Run o-- Delivery : caixa do coordenador
    Delivery o-- Message : mensagens do lote
    Dispatch ..> Message : relatórios e perguntas
    Task o-- DecisionGate : bloqueio de trabalho
```

O diagrama representa o domínio. Os registros concretos incluem `dispatch_contexts` e `worker_dispatches`. Isso permite distinguir uma Task pronta para dispatch, um worker pronto para receber trabalho e um processo que de fato produziu um resultado. [Schema de tentativas e estados][graph-schema] · [Estados do worker][worker-states] · [Observação de início][readiness]

## Do plano à execução

1. **Planejar e criar a tarefa.** `run-create` cria e vincula um Run. `task-create` registra uma tarefa com dependências. Também há o atalho `worker-start --spec`, que resolve ou cria o Run aplicável e registra trabalho junto com o início. Dependências precisam existir no mesmo Run. O banco cria a tarefa em `pending` quando há dependências por concluir e em `ready` quando pode começar. [Criação de Run][run-rpc] · [RPC de Task][task-rpc] · [Validação das dependências][tasks] · [Preparação de worker][worker-prepare]
2. **Reservar o Dispatch.** `worker-start` envia a operação ao runtime, que valida identidade, acesso ao Run, tarefa e colocação. Para o início local, o banco reserva a Task e grava a tentativa antes de lançar recursos externos. A transação impede que duas chamadas simultâneas tomem a mesma tarefa disponível. O caminho de nível mais baixo, `dispatch --inject`, também pode atribuir trabalho a um agente existente e entregar o preâmbulo. [CLI de início][cli-start] · [Reserva da tentativa][dispatch-start] · [Dispatch para sessão existente][manual-dispatch]
3. **Colocar e iniciar.** O coordenador pode indicar o workspace atual, outro workspace existente, ou um novo worktree Git filho ou de nível superior. Pode indicar a CLI do agente, opções como modelo e esforço ou o endereço de uma sessão existente. O Orca usa a configuração e as capacidades do host para escolher a superfície, prepara o workspace, faz as verificações de partida e registra o que foi criado. A colocação em outro Orca pareado usa `--on`. [Contrato da CLI][worker-spec] · [Pré-verificações e reserva][local-start] · [Colocação][placement] · [Factory de superfícies][surface-factory] · [Escolha de modo][mode]
4. **Entregar a tarefa.** O Orca monta um preâmbulo com Task ID, Dispatch ID, especificação e instruções para perguntar, escalar e concluir. Para chat estruturado, entrega como turno, com fila quando a sessão está ocupada. Para terminal, usa a entrega de prompt do runtime. Sessão criada, prompt entregue e turno observado são etapas distintas. Quando a partida demora, o runtime pode devolver um recibo de espera e seguir observando em background. Também há `start_unknown` para início que o host não conseguiu comprovar. [Preâmbulo][preamble] · [Entrega conforme superfície][deliver-preamble] · [Readiness em background][background-start] · [Liquidação da prontidão][readiness]
5. **Receber e convergir.** O worker envia `worker_done` com o resultado explícito, ou usa `ask` quando precisa de resposta. Ao aceitar um relatório de sucesso, o runtime atualiza a Task e torna elegíveis as dependentes que já satisfazem seus pré-requisitos. O coordenador recebe a mensagem e decide se inicia essas tarefas, faz follow-up ou encerra a supervisão. [Recebimento de relatório][send-report] · [Promoção de dependentes][task-settlement] · [Guia do coordenador][bundled-guide]

### Sequência de um worker supervisionado

```mermaid
sequenceDiagram
    participant C as Agente coordenador
    participant CLI as Orca CLI
    participant R as Runtime Orca
    participant DB as SQLite
    participant W as Worker em terminal ou chat
    participant N as Entrega de mail

    C->>CLI: worker-start com Task ou spec
    CLI->>R: orchestration.workerStart com ID da mutação
    R->>DB: Verifica e reserva Task, grava Dispatch
    R->>W: Cria ou reutiliza sessão no workspace
    R->>W: Entrega preâmbulo com Task ID e Dispatch ID
    R-->>CLI: Recibo de partida
    CLI-->>C: Devolve o recibo
    Note over C,W: O coordenador pode terminar o turno enquanto o worker continua
    W->>CLI: send worker_done com outcome e IDs
    CLI->>R: orchestration.send
    R->>DB: Valida autoria, grava mail e liquida a tentativa
    R->>N: Publica aviso após o commit
    N-->>C: Entrega no chat ou sinaliza caixa no terminal
    C->>CLI: Inspeciona, responde ou parte para a próxima tarefa
```

### Onde está o agendador?

O **DAG governa a elegibilidade**. O banco libera tarefas quando as dependências terminam. No fluxo `run-create` + `worker-start`, alguém precisa emitir o próximo dispatch. A skill sugere iniciar tarefas independentes em pequenos lotes e deixar o coordenador voltar por mensagens. O número de quatro inícios em paralelo citado pela skill é orientação operacional. A **profundidade de delegação** é outra regra, aplicada pelo runtime, com padrão 4. Um worker pode abrir helpers autorizados no seu escopo. O runtime acompanha a linhagem e `worker-stop` também pode parar os helpers, respeitando os casos preservados pelo usuário. [Promoção de elegibilidade][tasks-ready] · [Início em paralelo na skill][bundled-guide] · [Escopo de helpers][helper-scope] · [Limite de profundidade][depth] · [Stop em árvore][worker-stop]

O checkout ainda contém uma classe `Coordinator` com loop de polling, seleção de tarefas prontas e `maxConcurrent`, invocada pelos métodos RPC legados `orchestration.run` e `orchestration.runStop`. A documentação da CLI marca os comandos correspondentes como retirados. O loop legado explica parte do histórico da implementação. O fluxo público supervisionado usa a coordenação por agente descrita acima. [Aviso na documentação][official] · [RPC legado no checkout][legacy-rpc] · [Seleção por tick][legacy-loop]

### Exemplo de comandos

Em um Run de revisão, o coordenador pode delegar backend e interface em paralelo e criar uma Task de síntese com os dois IDs em `--deps`. O exemplo usa um Run previamente vinculado ao coordenador e os valores devolvidos pelos recibos. Cada comando de início leva uma tarefa a um agente diferente. A síntese fica elegível quando os dois relatórios de sucesso forem aceitos. [Comandos de Run e Task][cli-run-task] · [Início de worker][worker-spec] · [Promoção de dependentes][tasks-ready]

```bash
# Coordenador, dentro da sessão que vai receber os resultados
orca orchestration run-create --objective "Revisar backend e interface" --json
orca orchestration task-create --spec "Revisar o backend" --json
orca orchestration task-create --spec "Revisar a interface" --json
# Preencha task_backend e task_interface com os IDs devolvidos.
orca orchestration task-create --spec "Consolidar as revisões" \
  --deps "[\"$task_backend\",\"$task_interface\"]" --json
orca orchestration worker-start --task "$task_backend" --worktree current --agent codex --json
orca orchestration worker-start --task "$task_interface" --worktree current --agent claude --json

# Worker, usando os IDs do preâmbulo da sua tentativa
orca orchestration send --type worker_done --subject "Revisão concluída" \
  --body "Revisei o fluxo e registrei os achados no relatório." \
  --task-id "$task_id" --dispatch-id "$dispatch_id" --outcome succeeded --json
```

`succeeded` indica que o worker executou a tarefa pedida. Uma revisão que encontrou bugs pode concluir com sucesso e listar os achados. Para observar mensagens ainda não lidas sem consumi-las, existe `check --peek`. [Contrato no preâmbulo][preamble] · [Opções de check][cli-check]

## O que roda em background

| Camada | Como funciona no Orca |
| --- | --- |
| **Worker terminal** | O agente roda em uma PTY. O daemon de terminais é um processo separado, iniciado de forma destacada. O cliente pode se desconectar e voltar a anexar-se à PTY enquanto o daemon e a sessão seguem ativos. Isso dá continuidade à execução quando a janela fecha ou o cliente desconecta. |
| **Worker de chat** | O runtime cria uma sessão estruturada e entrega a tarefa pelo host de sessões. O Dispatch aberto retém a sessão durante a varredura de ociosidade. Uma sessão assentada pode descansar e, quando elegível, voltar como follow-up. Os adaptadores do agente fazem o trabalho do turno. |
| **Supervisão** | O runtime guarda estágio de partida, sinais de atividade e estado da tentativa. Observa saída real do processo e perda de contato. Após reinício, restaura evidência de autoridade, tenta reconhecer a sessão e tem caminhos de retomada ou oferta de retomada quando aplicável. |
| **Inspeção e descarte** | `worker-show`, `worker-read` e o Worker Dock projetam o estado persistido. `worker-release` pode arquivar a saída e liberar o terminal sob custódia do Orca. `--keep-open` protege o recurso da liberação automática. O agendador de liberação usa o próximo prazo devido e reavalia a atividade. |

[Daemon destacado][daemon-spawn] · [Desconexão preserva PTYs][daemon-disconnect] · [Restauração de sessões][restore-doc] · [Sessão estruturada de worker][structured] · [Saída do worker][worker-exit] · [Restauração da autoridade][startup-restore] · [Retomada de worker em terminal][restart-resume] · [Worker Dock][worker-dock] · [Arquivo de saída][release-archive] · [Auto-release][auto-release] · [Teardown][teardown-guide]

Uma execução em background pode estar aguardando login, setup, prontidão do agente, turno do modelo, resposta de uma pessoa ou contato com o host. A existência de uma aba, um estado ocioso e um recibo de enfileiramento são observações diferentes. **O relatório aceito é o que confirma o resultado da Task.** Se um worker em terminal sai sem reportar, o caminho de falha pode devolver a tarefa a `ready`. O circuit breaker desse caminho pode encerrá-la em `failed` após falhas repetidas. Em falhas de comunicação, `lost` indica perda de prova, enquanto `exited` identifica saída observada. [Prontidão observada][readiness] · [Falha e retorno para ready][dispatch-failure] · [Circuit breaker][breaker] · [Observação de saída][worker-exit]

O Orca apresenta também comandos em background e subagentes criados pelo próprio provedor como atividades internas de uma sessão estruturada. Essa visão tem contrato próprio de histórico e parada por item. Já as automações agendadas têm API própria de gatilhos e execuções. O vínculo de supervisão entre dois agentes do Orca é o Dispatch. [Atividades internas de uma sessão][provider-background] · [Automações agendadas][automations-doc]

```mermaid
flowchart TD
    A["Task criada"] --> D{"Dependências concluídas e gate liberado?"}
    D -->|Ainda não| B["pending ou blocked"]
    B -->|Conclusão de dependências ou decisão| D
    D -->|Sim| E["ready"]
    E -->|Coordenador pede início| F["Dispatch reservado e worker em starting"]
    F --> G{"Resultado da partida"}
    G -->|Confirmada pelo caminho aplicável| H["Worker em execução"]
    G -->|Sem prova suficiente| I["Espera supervisionada ou start_unknown"]
    I -->|Reconciliação confirma| H
    I -->|Falha confirmada| X["Tentativa falha"]
    H -->|Pergunta ou aprovação| J["Espera com aviso ao coordenador"]
    J -->|Resposta| H
    H -->|worker_done succeeded aceito| C["Task completed e dependentes podem ficar ready"]
    H -->|worker_done failed aceito| K["Task failed"]
    H -->|Saída sem relatório| X
    X -->|Retry permitido| E
    X -->|Falha terminal ou circuit breaker| K
    C --> L["Preserva, libera ou reabre a sessão para follow-up"]
```

Fluxo resumido. A coluna de estado de Task, a etapa do worker e a custódia do recurso têm transições próprias. Um retry explícito usa `--retry-of` para vincular a tentativa anterior. `worker-stop` atua no Dispatch e em seus helpers. `worker-release` atua na retenção do recurso depois da execução. Uma mensagem de follow-up dirigida a um Dispatch assentado pode abrir uma nova Task e reutilizar ou retomar uma sessão elegível. [Estados][records] · [Retry][worker-spec] · [Stop e filhos][worker-stop] · [Recibo de liberação][release-completion] · [Follow-up][follow-up]

## Mensagens, decisões e permissões

- **Mail para outra sessão.** `orchestration send` pode endereçar um Run, Dispatch ou sessão sem criar tarefa para cada mensagem. Quando a sessão é um chat, o Orca pode entregar a mensagem como entrada com autoria e contexto. Em terminal, o Orca pode avisar que há mail e o agente lê por `check`. O recibo de armazenamento, a entrega, a leitura e a execução de um turno têm evidências distintas. Para solicitar um turno nativo e acompanhar aquele pedido, há a API separada `agent send` / `agent wait`. [Semântica publicada de send][official] · [Entrega ao chat][structured-mail] · [Entrega de aviso ao terminal][terminal-mail] · [Conversa direta][agent-turn]
- **Consumo e wake.** A caixa de entrada tem seleção por destinatário, lote reservado e confirmação. A geração do leitor impede que o consumidor antigo confirme o lote de outro. Há `check` com espera e inspeção sem consumir. O notificador coordena waiters com o envio de avisos e pode retomar a entrega. A skill orienta o agente a encerrar o turno quando não há ação imediata, pois o Orca pode acordá-lo ao chegar um resultado. [Entrega persistida][delivery] · [Check e escopo][check] · [Notificador][notify-mail] · [Guia da skill][bundled-guide]
- **Pergunta, gate e permissão.** `ask` cria uma pergunta vinculada ao Dispatch e `reply` encaminha a resposta. Um gate é uma decisão do plano que muda a disponibilidade da Task. Uma aprovação libera ou recusa uma operação pedida pelo agente. Por padrão, uma pessoa concede a permissão. O coordenador pode negar com motivo e pode aprovar com motivo quando a configuração aplicável permite. [Ask][ask] · [Reply][reply] · [Gate][gate-store] · [Regra de aprovação][approvals] · [Padrões da configuração][settings]

## Padrões de projeto encontrados

| Padrão | Implementação | Efeito |
| --- | --- | --- |
| **Coordenador e executor** | Agente escolhe o plano via CLI. Runtime assume admissão, colocação, ciclo de vida e entrega. | Combina planejamento flexível com um contrato verificável para a execução. |
| **Máquinas de estado e reserva transacional** | Task, Dispatch e Worker têm estados separados. `BEGIN IMMEDIATE` reserva a tentativa. O sucesso liquida a Task e promove dependentes. | Início concorrente e conclusão tardia podem ser tratados sem atribuir o mesmo trabalho duas vezes. |
| **Mailbox durável e publicação após commit** | SQLite em WAL mantém estado e mensagens. Para `worker_done`, mail, transição e recibo de replay são gravados atomicamente antes do wake. | O coordenador acorda depois de o resultado estar disponível para leitura. |
| **Chave de idempotência e reconciliação** | Registro de mutação associa identidade, request ID, método e hash do payload. A repetição pode usar recibo ou inspecionar o Dispatch persistido. | Diante de timeout, o operador pode descobrir o efeito anterior sem lançar uma segunda sessão às cegas. |
| **Fencing de autoridade** | O contexto é vinculado ao Dispatch e à sessão ou encarnação de processo pertinentes. A caixa de entrada também usa geração do consumidor. | Um relatório de tentativa anterior, uma sessão substituída ou um consumidor antigo têm verificação específica antes de alterar estado. |
| **Factory e adaptadores de superfície** | O caminho de colocação escolhe chat estruturado ou sessão de terminal e usa o runtime do agente apropriado. | O protocolo de coordenação é compartilhado por agentes com mecanismos de execução diferentes. |
| **Observação e projeção** | Worker Dock e CLI consultam fatos de execução, registros de tentativa e mail. | A UI apresenta a diferença entre estado confirmado, atividade e falta de evidência. |

[Reserva transacional][dispatch-start] · [Persistência em WAL][db] · [Conclusão e publicação][send-report] · [Recibos de replay e situações incertas][mutations] · [Validação de identidade do relatório][report-admission] · [Factory de lançamento][surface-factory] · [Worker Dock][worker-dock]

### Execução em outro host

Com `--on` e a capacidade `orchestration.remote-owned-workers.v1`, **a Task continua no grafo do Orca coordenador e o servidor executa e supervisiona a tentativa como dono local**. O coordenador reserva a colocação antes de chamar o servidor, mantém o vínculo entre Runs e aplica o resultado da tentativa à Task de origem. A comunicação usa uma fila persistida com sequência e confirmação. Para servidores mais antigos, há o fluxo de attachment federado com compatibilidade e limitações próprias. Ao perder contato, o runtime pode manter a reserva e reconciliar a resposta depois. [Roteador por capacidade][remote-route] · [Início e reserva remotos][remote-start] · [Fila persistente entre servidores][peer-queue] · [Liquidação no Run de origem][task-settlement] · [Attachment legado][legacy-remote]

## Aplicação ao PoC

Para reproduzir a parte essencial, o recorte é **Run + Task + Dispatch + Mail**. Uma API de comandos pode expor início, inspeção, perguntas, resultado e cancelamento. A interface pode mostrar a tentativa e o host que a executa, com um link para a sessão. A propriedade crítica é emitir um novo Dispatch por tentativa e confirmar resultados contra o Dispatch correto, inclusive depois de um timeout ou retry.

A camada de execução pode evoluir por adaptadores, por exemplo um primeiro runtime de chat ou terminal. Dependências e gates entram na mesma máquina de elegibilidade quando o fluxo exigir fan-in. A aprovação de ferramentas pertence à política do host. Federação, retomada e auto-release são extensões do ciclo de vida. No Orca, ACP e os adaptadores específicos pertencem à execução da sessão estruturada, enquanto a coordenação descrita aqui passa pela CLI e pelos RPCs do Orca. [Estudo do chat do Orca](orca-chat-arquitetura.md) · [Autoridade do worker][report-admission] · [Resolução de resultado][task-settlement]

[official]: https://orca.dev/docs/cli/orchestration
[restore-doc]: https://orca.dev/docs/model/session-restore
[automations-doc]: https://orca.dev/docs/cli/automations
[cli-run-task]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/specs/orchestration.ts
[cli-check]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/specs/orchestration.ts#L54-L89
[provider-background]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/structured-sessions/history/structured-agent-session-background-task-capability.ts
[bundled-guide]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/skills/guides/orchestration.md#L20-L118
[run-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/runs/runs.ts#L50-L66
[worker-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/worker-start-method.ts#L40-L146
[worker-prepare]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/worker-start-method.ts#L198-L264
[records]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/orchestration-records.ts#L18-L145
[core-schema]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/schema/create-core-tables-sql.ts
[graph-schema]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/schema/create-graph-tables-sql.ts#L152-L273
[gate-store]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/decision-gates/decision-gate-store.ts#L22-L149
[worker-states]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/worker-dispatch/worker-dispatch-state.ts#L1-L11
[readiness]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/start/readiness/worker-start-readiness-settlement.ts#L40-L235
[task-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/messaging/message-methods.ts#L52-L94
[tasks]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/tasks/task-store.ts#L15-L89
[tasks-ready]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/tasks/task-store.ts#L203-L240
[cli-start]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/orchestration/workers/worker-launch-handler.ts#L58-L109
[dispatch-start]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/worker-dispatch/worker-dispatch-start.ts#L77-L215
[manual-dispatch]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/runs/dispatch-methods.ts#L121-L255
[worker-spec]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/specs/orchestration-worker-specs.ts#L5-L52
[local-start]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/start/local-worker-start.ts#L77-L151
[placement]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/start/placement/worker-start-agent-placement.ts#L87-L221
[surface-factory]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/start/placement/worker-surface-factory.ts#L30-L89
[mode]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/structured-workers/orchestration-worker-start-mode.ts#L19-L72
[preamble]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/workers/launch/worker-dispatch-preamble.ts#L119-L171
[deliver-preamble]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/start/readiness/deliver-worker-dispatch-preamble.ts#L38-L150
[background-start]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/start/readiness/worker-start-background-readiness.ts#L96-L234
[send-report]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/messaging/send-point-to-point.ts#L169-L233
[task-settlement]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/dispatch-context/attempt-task-settlement.ts#L12-L113
[helper-scope]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/start/admission/helper-start-scope.ts
[depth]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/orchestration/workers/nested-worker-depth.ts#L8-L44
[worker-stop]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/worker-stop.ts#L30-L113
[legacy-rpc]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/gates/gates.ts#L14-L83
[legacy-loop]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/coordinator/coordinator.ts#L230-L307
[daemon-spawn]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/daemon/launch/daemon-launched-child-spawn.ts#L205-L215
[daemon-disconnect]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/daemon/providers/adapter/daemon-pty-event-subscriptions.ts#L285-L315
[structured]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/structured-workers/orchestration-structured-worker-session.ts
[worker-exit]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/workers/lifecycle/worker-exit-observation.ts#L30-L163
[startup-restore]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/terminal-authority/startup-worker-authority-restore.ts#L8-L59
[restart-resume]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/workers/restart-resume/terminal-worker-restart-resume.ts
[worker-dock]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker-dock-methods.ts#L45-L144
[release-archive]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/release/worker-release-archive-capture.ts
[auto-release]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/terminal-authority/release/worker-terminal-auto-release-scheduler.ts#L24-L89
[teardown-guide]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/cli/skills/guides/orchestration/references/worker-teardown.md
[dispatch-failure]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/dispatch-context/dispatch-completion.ts#L141-L213
[breaker]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/dispatch-context/dispatch-circuit-breaker.ts#L1
[release-completion]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/worker/release/worker-release-completion.ts
[follow-up]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/messaging/worker-follow-up.ts
[structured-mail]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/mailbox/structured-pointer/structured-mailbox-pointer-delivery.ts
[terminal-mail]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/mailbox/terminal-pointer/mailbox-pointer-delivery.ts
[agent-turn]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/agent-conversations/agent-conversation-methods.ts#L65-L80
[delivery]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/messages/role-mailbox-delivery.ts#L101-L229
[check]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/messaging/check-methods.ts#L36-L156
[notify-mail]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/mailbox/notifications/mailbox-notification-coordinator.ts#L103-L140
[ask]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/messaging/ask-methods.ts#L143-L204
[reply]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/messaging/reply-method.ts#L48-L111
[approvals]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/methods/orchestration/access/worker-approval-access.ts#L26-L60
[settings]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/shared/settings/default-global-settings.ts#L171-L177
[db]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/orchestration-db.ts#L117-L143
[mutations]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/rpc/orchestration/mutations/orchestration-mutation-executor.ts#L81-L250
[report-admission]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/workers/reports/worker-report-admission.ts#L27-L71
[remote-route]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/federation/remote-owned/remote-owned-route.ts#L146-L181
[remote-start]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/federation/remote-owned/remote-owned-start.ts#L130-L223
[peer-queue]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/db/peer-runs/peer-run-queue-sql.ts#L5-L87
[legacy-remote]: https://github.com/stablyai/orca/blob/7f3c8e2a6e599b2986adc08bf8079fd635db6651/src/main/runtime/orchestration/legacy-remote-home/federated-worker-start.ts
