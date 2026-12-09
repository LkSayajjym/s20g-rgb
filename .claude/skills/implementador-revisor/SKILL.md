---
name: implementador-revisor
description: Fluxo obrigatório para qualquer implementação ou mudança de código neste repositório. Um agente implementador escreve, um revisor independente (que não escreveu o código) revisa o diff, e os dois se confrontam até o revisor aprovar. Use sempre que for implementar, corrigir ou refatorar algo que não seja trivial (uma linha).
---

# Implementador + revisor independente

Toda implementação passa por dois agentes que se confrontam. O objetivo é que o resultado saia o mais correto possível: quem escreve não é quem aprova.

## Fluxo

1. **Divida o trabalho em lotes** que caibam numa revisão (uma área ou funcionalidade por vez). Se o trabalho for grande, informe ao usuário quantos lotes são e a estimativa de cada um.

2. **Implementador** (subagente `general-purpose`). O brief deve ter:
   - o objetivo e o escopo exato: o que entra e o que fica de fora;
   - os padrões a seguir, apontando um commit ou arquivo de referência quando houver;
   - as regras do projeto (CLAUDE.md, docs);
   - as verificações obrigatórias ao final: formatter, lint/analyze sem aviso novo em relação à base, e toda a suíte de testes passando;
   - **não fazer commit**;
   - relatório conciso em pt-BR: arquivos tocados, decisões tomadas, sobras justificadas, resultado das verificações.

3. **Revisor independente** (um subagente novo, sem o contexto do implementador). O brief deve ter:
   - ser cético e **não editar arquivos**;
   - revisar o `git diff` não commitado;
   - focar em bugs reais, com cenário concreto: regressões de comportamento, casos de borda, contratos quebrados com outras áreas, dados persistidos, segurança;
   - listar os pontos de risco específicos daquele lote, por exemplo o que o implementador disse ter decidido;
   - rodar lint e testes por conta própria;
   - responder com uma lista de achados (severidade, `arquivo:linha`, cenário) e uma recomendação final.

4. **Confronto.** Repasse os achados ao **mesmo** implementador (via SendMessage, que mantém o contexto dele).
   - Ele corrige o que proceder.
   - Quando discordar, justifica.
   - Se as correções forem relevantes ou houver discordância, volte ao revisor.
   - Repita até o revisor aprovar.

5. **Feche o lote.**
   - Rode os testes você mesmo antes de confirmar qualquer coisa.
   - Faça o commit do lote, se o usuário autorizou commits.
   - Informe ao usuário o que foi feito, o que ficou pendente e o que não foi verificado (por exemplo, conferência visual na tela).

## Regras

- Nunca relate o resultado de um agente antes da notificação de conclusão dele.
- O relatório de um agente não é prova. Confira o diff e os testes antes de dizer que está pronto.
- Pendências fora do escopo do lote não se perdem: registre-as para o próximo lote ou em um documento do projeto.
- Mantenha o usuário informado de qual etapa do lote está em andamento.
