# Arquitetura da orquestração do AI-DLC

O projeto é a entrada do fluxo. Um agente conduz a etapa atual, e a pessoa revisa os artefatos e decide se deseja continuar. O encerramento com artefatos é uma entrega válida mesmo quando a implementação ainda não começou.

## Responsabilidades

| Área | Responsabilidade |
| --- | --- |
| [Workspace](../apps/macos/AIDLC/Workspace/) | Exibe a etapa, os documentos, as decisões disponíveis e as conversas associadas ao projeto. As abas compartilham a mesma pasta de trabalho selecionada. |
| [Processo](../apps/macos/AIDLC/Process/) | Escolhe o modo do centro (Situar-se, Conversar, Responder, Revisar ou Acompanhar) por uma política pura e projeta o mapa, a linha do tempo, as lentes, as dependências e o quadro a partir dos documentos canônicos. Não registra decisões. [ADR 0009](adr/0009-mode-based-process-surface.md) |
| [Conversas](../apps/macos/AIDLC/Conversations/) | Gerencia transcript, fila, rascunhos, preferências de sessão e retomada. Cada conexão tem sua própria identidade de tentativa para descartar eventos atrasados. |
| [Adaptadores de agente](../internal/agents/) | Executam turnos no papel autorizado. As consultas leem o checkout sem registrar decisões do ciclo de vida. |
| [Estado da metodologia](../internal/workflow/) | Lê a fase e a etapa de `aidlc-docs/aidlc-state.md`, identifica decisões pendentes e mantém a projeção de estado. Lê também unidades, dependências, histórias e planos de código para a rota somente leitura `project overview`. |
| [Políticas do harness](../internal/harness/) | Admitem turnos, decisões e transições. Reservam o acesso de cada turno, associam os recibos à revisão aplicável e registram o resultado de conferências. |

## Do planejamento à implementação

1. A preparação estabelece a visão e o ambiente técnico. O planejamento lê o checkout real e publica apenas os artefatos de planejamento previstos. A consulta auxiliar permanece somente leitura.
2. Cada aprovação do AI-DLC v1 é uma parada humana, inclusive as etapas de design de Construction, a geração de código e Build and Test. Toda parada oferece uma saída. As respostas e aprovações pertencem à etapa e à revisão apresentadas. Uma alteração dos artefatos exige conferir novamente a revisão. Permissões de ferramenta seguem o turno que as solicitou.
3. Ao concluir as etapas aplicáveis de Inception, **Encerrar com artefatos** grava `aidlc-docs/handoff.md` e fecha a execução. **Iniciar Construction** registra uma autorização explícita vinculada ao pacote aprovado e libera a implementação.
4. Ao retomar, a aplicação recupera o estado salvo da conversa e tenta recuperar a sessão anterior quando o adaptador oferece suporte. Entregas incertas ficam retidas até a pessoa escolher uma ação de recuperação.

O fluxo do coordenador e a aplicação dos limites de acesso estão em [coordinator.go](../internal/agents/coordinator.go). A decisão de ciclo de vida fica em [lifecycle.go](../internal/harness/lifecycle.go), e a admissão de turnos em [turn_policy.go](../internal/harness/turn_policy.go).

## Conferências e concorrência

As conferências guardam tentativas identificadas, resultados e revisões. Quando o plano aprovado contém uma divisão de unidades com dependências, a revisão pode produzir verificações de escopo e dependências. A síntese aguarda os relatórios aplicáveis. A implementação continua com o agente principal na sequência aprovada. [Conferência de revisão](../internal/harness/reviews.go) · [Análise das unidades](../internal/harness/review_units.go)

Uma evolução para tarefas auxiliares que escrevam código deve definir isolamento por tarefa, identidade de tentativa e integração explícita dos resultados. A autoridade para registrar decisões e avançar a metodologia continua vinculada ao projeto.

A regressão de [ciclo de vida](../apps/macos/tests/verify-lifecycle.sh) exercita planejamento isolado, revisão, queda de sessão, retomada, encerramento e autorização de construção.
