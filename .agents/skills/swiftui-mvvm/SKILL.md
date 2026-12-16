---
name: swiftui-mvvm
description: Projeta, implementa, revisa e testa interfaces macOS do AI-DLC Harness em SwiftUI e AppKit. Use para componentes, qualidade visual, acessibilidade, estado MVVM, efeitos, concorrência Swift 6, desempenho do chat e integração da UI com o helper Go.
---

# SwiftUI com MVVM no AI-DLC Harness

Parta da tarefa da pessoa e da entrada real no app. Antes de editar, confira as [instruções do projeto](../../../AGENTS.md) e o [alvo do Xcode](../../../apps/macos/AIDLC.xcodeproj/project.pbxproj). Identifique quem possui o dado, qual ação pode alterá-lo e o que precisa sobreviver ao trocar de aba, janela ou sessão.

## Escolher o desenho

- **Interação visual local.** Use estado privado para expansão e foco ligados à identidade da view. Mantenha o rascunho compartilhado no dono da conversa. Um controle simples pode receber um valor e uma ação.
- **Apresentação.** Derive conteúdo, rótulos, estado vazio e disponibilidade de ações da mesma fonte. Use `Binding` quando o dono autoriza edição direta. Encaminhe mudanças com regras por uma intenção tipada.
- **Transições coordenadas.** Aplique Functional Core / Imperative Shell. Uma política pura recebe valores e decide o próximo estado e os efeitos. O ViewModel em `@MainActor` coordena a execução pelos adaptadores, revalida o contexto após esperas e devolve resultados como ações. Introduza um reducer quando a sequência de eventos, falhas ou cancelamento justificar.
- **Autoridade.** O helper mantém o andamento canônico do AI-DLC. Preserve a revisão e a aprovação explícita para Construction. Uma resposta de chat, a retomada do histórico ou a seleção de uma opção comum não concedem essa autorização.

## Consultar conforme a mudança

| Decisão | Referência |
| --- | --- |
| Dividir política, projeção e efeitos, extrair componentes ou revisar um ViewModel | [Arquitetura funcional e apresentação](references/arquitetura-e-apresentacao.md) |
| Escolher observação, ciclo de vida, concorrência ou diagnosticar streaming lento | [SwiftUI, exemplos e desempenho](references/swiftui-e-exemplos.md) |
| Refinar hierarquia, densidade, janelas, comandos, foco ou acessibilidade | [UI nativa e revisão visual](references/ui-nativa-macos.md) |
| Integrar editor, seleção, atalhos, pasteboard ou outro controle AppKit | [Ponte SwiftUI e AppKit](references/swiftui-appkit.md) |
| Selecionar regressões de política, ViewModel, editor, janela ou helper | [Estratégia de testes](references/estrategia-de-testes.md) |
| Criar cenários do chat, reproduzir regressões, comparar capturas ou conferir efeitos e recibos | [Presentation Lab](../presentation-lab/SKILL.md) |
| Revisar arquitetura, automatizar invariantes ou configurar CI | [Funções de aptidão](references/funcoes-de-aptidao.md) |

## Verificar e comunicar

Associe a mudança a uma asserção observável. Para controles interativos, confira **estado, aparência e efeito** conforme o risco. Um botão pode parecer correto e enviar o conteúdo errado. Inclua um caso em que a ação deve ser rejeitada se houver restrição de contexto, autorização ou envio duplicado.

Para mudanças de código, selecione as verificações pelo [guia de contribuição](../../../CONTRIBUTING.md#run-the-checks). Use `python3 scripts/check.py --explain` quando disponível. Para alterações no app, compile o scheme `AIDLC` e exercite a rota afetada com a fixture adequada. Se mudar o contrato Go, verifique os dois lados. Em revisões, indique a falha reproduzível e seu impacto. Distinga o que foi compilado, executado com fixture, observado na interface e confirmado com provedor real. Registre lacunas de ambiente.

Consulte o [catálogo de referências externas](../../../docs/referencias-externas.md#native-interface-guidance) para os padrões da plataforma.
