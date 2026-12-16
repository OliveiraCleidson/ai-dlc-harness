# Testes da apresentação macOS

## Escolher pelo risco

Comece pela verificação mais simples que falharia diante do defeito. Acrescente integração quando a mudança atravessar fronteiras. Para um componente interativo, descreva o estado inicial, o gesto, o resultado visível e os efeitos esperados, inclusive os proibidos. Compare com um valor conhecido de antemão. Recalcular a expectativa com a política em teste pode reproduzir o mesmo erro.

| Mudança | Primeira verificação | Evidência adicional quando aplicável |
| --- | --- | --- |
| Política, projeção ou reducer | Execute entradas determinísticas e compare estado e sequência de efeitos. Inclua repetição ou evento fora de ordem | Transporte falso para conferir o comando efetivamente emitido |
| Markdown, tipografia, layout | Inspecione os blocos e a view real na menor largura útil e em janela ampla | Capturas nos dois temas, geometria, seleção, rolagem do código e links |
| Botão, permissão ou envio | Confira disponibilidade e registre o destino, a carga e o número de chamadas | Acione por teclado e mouse. Teste atalho com controle indisponível, clique repetido e mudança de contexto |
| Editor ou ponte AppKit | Exercite seleção, composição de caracteres, undo e foco com o editor real | Troque de aba durante a edição e abra duas janelas quando suportado |
| Streaming e reconexão | Use o transporte de fixture, entregue eventos de A após abrir B e compare cada marco | Verifique rascunho e rolagem em janela. Meça o desempenho com a mesma carga nas duas revisões |
| Histórico ou rascunho | Use SQLite temporário e reabra dados anteriores à mudança | Confirme isolamento entre projetos e ausência de reenvio ao restaurar |
| Contrato com o Go | Confira exemplos de entrada e saída nos dois lados. Execute os testes do helper | Fixture ponta a ponta e integração real separada quando necessária ao aceite |

## Verificações do repositório

Na raiz, consulte [CONTRIBUTING](../../../../CONTRIBUTING.md#run-the-checks). Use `python3 scripts/check.py --explain` para inspecionar a seleção, com `--base origin/main` quando essa for a base correta para mudanças commitadas. O seletor executa sobre a árvore de trabalho.

- Para política e estado, escolha os grupos em [verify-headless.sh](../../../../apps/macos/tests/verify-headless.sh). Ao mover fontes, confira as listas explícitas de `swiftc` e do projeto Xcode.
- Para mudanças no produto, compile o scheme `AIDLC` conforme o [README](../../../../README.md#build-from-the-terminal). Veja os modos em `apps/macos/tests/verify-onboarding.sh --help`. Execute jornadas gráficas sequencialmente em sessão desbloqueada com Acessibilidade habilitada. Use `--workspace-restore` para retomar projetos e `--agent-context` para trocas de agente.
- Para mudanças Go, rode `go test -race ./...` e `go vet ./...`. Exercite ciclo de vida e importação com `apps/macos/tests/verify-lifecycle.sh` e `apps/macos/tests/verify-import.sh` quando a mudança atingir essas fronteiras.

## Quando usar o Presentation Lab

Para uma regressão do chat, use a [skill do Presentation Lab](../../presentation-lab/SKILL.md) para selecionar o cenário, verificar a carga enviada, comparar imagens ou reproduzir uma falha de recuperação. Se o gesto depender da composição da janela, da sessão do projeto ou de uma escrita do helper, complete a prova no Harness com a fixture pertinente. Em revisões, indique a primeira divergência e qual fronteira foi exercitada.
