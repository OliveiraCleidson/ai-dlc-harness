---
name: presentation-lab
description: Cria cenários e verifica regressões do chat macOS do AI-DLC Harness com Presentation Lab, aidlc-ui ou MCP local. Use ao validar renderização, gestos, respostas Go e Swift, recibos, replay, desempenho ou a sensibilidade dos testes.
---

# Presentation Lab do AI-DLC Harness

Comece pelo comportamento que poderia quebrar. Identifique o componente compartilhado, a intenção produzida e o destino do efeito. Para desenhar a view ou alterar a política do ViewModel, consulte [SwiftUI e MVVM](../swiftui-mvvm/SKILL.md). Para reproduzir ou validar a mudança, siga a trilha relevante abaixo.

## Escolher a prova

Na raiz do repositório, consulte o [guia do Lab](../../../apps/macos/PresentationLab/README.md) e descubra os casos da revisão atual.

```sh
scripts/aidlc-ui list --json
python3 scripts/check.py --explain
```

Para uma revisão somente documental, use o código e as evidências disponíveis. Para uma correção, procure reproduzir o defeito primeiro e repita a mesma verificação depois. Escolha as dimensões que o risco exige.

| Dimensão | Pergunta | Onde verificar |
| --- | --- | --- |
| Estado | O que habilita, bloqueia ou encerra a ação? | Política pura, projeção e fixture |
| Aparência | O conteúdo continua legível e alcançável? | Captura, geometria e referência aprovada quando existir |
| Interação | O gesto chega ao controle correto? | Janela real, foco, teclado e Acessibilidade |
| Efeito | Qual comando foi emitido, para quem, com quais valores e quantas vezes? | Intenção tipada, transporte falso e helper |
| Recuperação | O que sobrevive à queda, à troca de conversa e à reabertura? | Replay, SQLite temporário e nova instância |

## Consultar por tarefa

| Tarefa | Procedimento |
| --- | --- |
| Adicionar uma família ou conferir seleção automática | [Cenários e fixtures](references/cenarios-e-fixtures.md) |
| Escolher comandos, filtros, ambiente e ferramentas | [CLI e MCP](references/cli-e-mcp.md) |
| Investigar recorte, layout instável ou diferenças de pixels | [Renderização e regressão visual](references/renderizacao-e-regressao-visual.md) |
| Conferir revisão, envio e ausência de ações extras | [Interações e efeitos](references/interacoes-e-efeitos.md) |
| Validar o protocolo compartilhado entre app e helper | [Contratos Go e Swift](references/contratos-go-swift.md) |
| Reproduzir quedas, retomadas e eventos antigos | [Replay e recuperação](references/replay-e-recuperacao.md) |
| Simular perda de armazenamento ou falha na escrita | [Injeção de falhas](references/injecao-de-falhas.md) |
| Provar que a suíte detecta um erro conhecido | [Testes de mutação](references/testes-de-mutacao.md) |
| Medir streaming e investigar demora ao digitar | [Desempenho](references/performance.md) |
| Verificar teclado, foco e leitura assistida | [Acessibilidade](references/acessibilidade.md) |
| Entregar diagnóstico ou decidir se a regressão foi resolvida | [Evidências e aceite](references/evidencias-e-aceite.md) |

Use entradas sintéticas e diretórios descartáveis. Mantenha histórico pessoal, credenciais e projetos reais fora de fixtures e relatórios. Preserve decisões formais do AI-DLC. Uma resposta comum jamais autoriza Construction. Execute integrações reais somente no escopo solicitado.

Na conclusão, indique o caso, o efeito observado e os limites da prova. Uma execução verde cobre os casos que constam no resultado. Confira se inclui o cenário em questão antes de encerrar o achado.
