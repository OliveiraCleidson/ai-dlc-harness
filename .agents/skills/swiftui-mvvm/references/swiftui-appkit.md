# Integração entre SwiftUI e AppKit

Use controles SwiftUI quando atenderem à tarefa no alvo de implantação. Isole a ponte quando a interação depender de seleção detalhada, composição de texto, cadeia de respondedores ou integração com um controle AppKit existente. Comece pelo [editor do chat](../../../../apps/macos/AIDLC/Conversations/ChatComposer.swift) e pelo [observador de rolagem](../../../../apps/macos/AIDLC/Conversations/ChatScrollObserver.swift).

## Sincronizar sem perder uma edição

| Fronteira | Decisão | Falha a reproduzir |
| --- | --- | --- |
| `makeNSView` | Configure o editor, delegado, undo, nome e identificador acessíveis. Entregue a referência ao dono que controla esse campo | Abrir duas janelas faz o segundo editor assumir os atalhos da primeira |
| `updateNSView` | Atualize as entradas do coordenador. Compare texto e contexto antes de substituir conteúdo ou mover o cursor | Um fragmento recebido no transcript reposiciona o cursor no fim do rascunho |
| `Coordinator` | Devolva a edição ao dono uma vez. Revalide editor, texto e contexto em callbacks adiados. Diferencie atualização programática e digitação para evitar ciclos | Mudar de conversa com texto idêntico entrega a seleção à conversa anterior |
| Desmontagem | Remova observadores, tarefas e referências instalados pela ponte quando cessar a propriedade. Ao limpar uma referência compartilhada, confirme que ela ainda aponta para a instância desmontada | Fechar A depois de abrir B desconecta B ou deixa A recebendo eventos |

Trate a seleção de `NSTextView` como `NSRange` em UTF-16. Valide `Range(range, in: text)` contra a versão atual antes de substituir o trecho. Teste com emoji, caracteres compostos e texto selecionado. Para mudanças de estilo, preserve o texto, a seleção e a pilha de desfazer. Ao substituir o rascunho por outro, escolha explicitamente onde a seleção deve ficar.

Enquanto `hasMarkedText()` for verdadeiro, deixe o método de entrada concluir a composição. Evite substituir o texto, aceitar sugestões ou interpretar Return como envio. Depois da confirmação, reavalie a edição vigente. Verifique a troca de conversa durante a composição para que a confirmação tardia não contamine outro rascunho.

## Foco, teclas e efeitos do sistema

- Direcione o foco à janela e ao editor da ação. Preserve o primeiro respondedor durante renderizações comuns. Ao fechar um painel, restaure o foco somente se a cena e o destino continuarem válidos e a pessoa não tiver escolhido outro controle.
- Ao interceptar um comando em `NSTextViewDelegate`, consuma apenas a tecla realmente tratada. Exercite Return com sugestão aberta, seleção ativa, texto em composição e modificadores. Conte as intenções emitidas. Uma tecla não deve aceitar uma sugestão e enviar o turno ao mesmo tempo.
- Em componentes reutilizáveis, passe uma ação para copiar, abrir um link ou exibir uma prévia. Na execução normal, o adaptador usa o recurso do sistema. Em testes, registre destino, conteúdo e quantidade de chamadas. Para exercitar AppKit, use `NSPasteboard.withUniqueName()` e `releaseGlobally()` ao final. Preserve a área de transferência pessoal.
- Verifique separadamente a ação programática e a interação real. Acionar um botão via AppKit não exercita a ordem de Tab, a área clicável ou o anúncio do VoiceOver. Para capturas fora de tela, consulte a [estratégia de testes](estrategia-de-testes.md).
