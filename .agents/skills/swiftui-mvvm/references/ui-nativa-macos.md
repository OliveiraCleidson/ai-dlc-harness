# UI nativa macOS com SwiftUI

Use os padrões do macOS para as interações que as pessoas já conhecem. No AI DLC, comece pelos componentes e estilos existentes. Para um comportamento que o SwiftUI disponível no alvo não oferece, avalie integrar só o controle necessário com `NSViewRepresentable`, preservando o foco e a semântica de acessibilidade.

## Janela, navegação e densidade

- Comece pelo conteúdo da tarefa. Use `NavigationSplitView` se navegação, seleção e detalhe precisarem coexistir. Use `List(selection:)` para navegar por itens e `Table` quando comparar ou ordenar atributos por coluna fizer parte da tarefa. Um inspetor serve para propriedades da seleção e pode ser recolhido para liberar espaço.
- Defina a menor janela pelo que a pessoa ainda consegue fazer nela. Preserve o conteúdo principal e a ação essencial ao estreitar, permitindo recolher painéis secundários. Em fluxos com várias janelas, mantenha a rota, a seleção e os filtros locais à cena quando a pessoa precisar trabalhar com contextos independentes. Preferências do app cabem em `Settings`.

## Comandos, seleção e teclado

- Use `Commands` para ações descobríveis na barra de menus, `.toolbar` para ações frequentes e `.contextMenu` para ações sobre a seleção. Quando a mesma ação aparece em mais de um lugar, compartilhe seu destino e sua regra de disponibilidade. Em apps com várias janelas, use o contexto da cena ativa para resolver a ação, por exemplo com `FocusedValueKey` e `.focusedSceneValue`.
- Preserve atalhos do sistema, como `⌘W` e `⌘Z`, e ofereça atalhos próprios para ações frequentes e descobríveis. Deixe visível o foco do teclado e use `@FocusState` para transições intencionais, como voltar ao campo ao fechar uma edição. Teste `Tab`, `Shift–Tab`, setas e `Esc` onde se aplicam. Em editores de texto, preserve seleção, composição por métodos de entrada e ações de edição ao tratar teclas.
- Use `.searchable` para busca persistente de conteúdo e comunique seu escopo. Diferencie uma coleção vazia de uma busca sem resultados. Ao mudar o filtro, preserve a seleção enquanto ela continuar válida e trate explicitamente o detalhe se o item selecionado sair dos resultados.

## Feedback e continuidade

- Mostre espera, sucesso ou falha perto da ação. Use `ProgressView` determinado quando houver progresso mensurável e ofereça cancelamento quando a operação suportar. Para falha recuperável, preserve a entrada e ofereça uma ação específica. Use alerta para decisões que realmente precisam interromper e ofereça desfazer quando a operação for reversível.
- Ao alterar o chat, verifique duas situações com resposta em andamento. Perto do fim, a conversa pode acompanhar as mensagens. Quando a pessoa está lendo conteúdo anterior, preserve a posição e mantenha disponível o caminho para voltar ao fim. Em falhas de conexão ou envio, preserve o rascunho e mantenha visíveis o estado e a ação aplicáveis à conversa atual.

## Aparência, acessibilidade e disponibilidade

- Prefira controles nativos, estilos de texto do sistema, `Label` e cores semânticas. Use tamanho, peso e espaçamento para indicar hierarquia. Em status relevantes, combine texto ou símbolo com cor. Dê nome acessível a controles só com ícone e confira tema claro, escuro, aumento de contraste, redução de transparência e redução de movimento quando afetarem a mudança.
- O alvo do projeto é macOS 13. `NavigationSplitView`, `Table` e `@FocusState` podem compor o caminho base. Confirme a disponibilidade do overload usado, especialmente ao seguir exemplos recentes. `.inspector` e `ContentUnavailableView` exigem macOS 14 ou posterior. Quando necessários, um painel na área de trabalho e uma composição de `Label`, `Text` e ação cobrem os mesmos papéis no macOS 13. [Alvo do projeto](../../../../apps/macos/AIDLC.xcodeproj/project.pbxproj)
- Deixe os componentes do sistema adotarem a aparência da versão em execução. Para um efeito Liquid Glass personalizado que tenha função na interface, `glassEffect` exige macOS 26 ou posterior. Preserve um estilo nativo funcional no caminho compatível.

## Verificação da mudança

Escolha cenários que exercitem o comportamento alterado no app em execução.

1. Conclua a tarefa principal com teclado e mouse. Confira foco e seleção ao trocar de contexto, fechar um painel ou retornar de erro.
2. Redimensione entre o mínimo efetivo e uma janela ampla. Abra duas janelas se o fluxo permitir e confira em qual delas os comandos agem.
3. Exercite os estados relevantes com dados realistas, como busca sem resultados, carregamento, erro recuperável e resposta em streaming. Se houver travamentos ou saltos visíveis, reproduza o fluxo no Instruments e investigue o custo e a frequência das atualizações.
4. Quando mudar interações ou semântica, percorra o fluxo com VoiceOver e use Accessibility Inspector nas telas afetadas. Compile com o alvo mínimo do projeto e registre em que versão do macOS as interações foram exercitadas.

Consulte as [referências de desenvolvimento](../../../../docs/referencias-externas.md#native-interface-guidance).
