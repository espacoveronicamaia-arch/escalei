# Correções da avaliação cega — preparação

**Data:** 2026-12-14
**Branch:** `fix/avaliacao-cega-2026-12-14`
**Commit base:** `7c2124d546193a7eb43354506f31855328e52ad5` (branch `main`)

> **Não publicar sem aprovação explícita de Carlos.** Esta branch é só de preparação/correção. Nada aqui vai para a `main`, para o Cloudflare Pages ou para o Supabase sem aprovação separada de cada etapa.

## Objetivo

Fechar os vazamentos da avaliação cega e os bugs de interface observados nos testes internos de 2026-12-14, sem reconstruir o app e sem mexer ainda em oferta, preços ou expansão de funcionalidades.

## Achados confirmados

1. **Vazamento na interface (teste com dois navegadores, 2026-12-14):** antes de a empresa avaliar, o perfil dela já mostrava a nota (4 estrelas) e o comentário exato do profissional.
2. **View da empresa sem regra cega:** `avaliacoes_empresa_visiveis` filtra apenas avaliações de profissionais, sem exigir os dois lados nem 72 horas. A view `avaliacoes_visiveis` já aplica a regra correta (dois lados ou mais de 72 horas).
3. **Leitura pública da tabela:** existe policy de leitura pública de todas as linhas de `avaliacoes`, inclusive não reveladas.
4. **Médias imediatas:** trigger de recálculo e `avaliar_empresa` atualizam `nota_media` com todas as avaliações, sem filtro de revelação; `empresas_ranking` usa a view sem condição cega.
5. **Dois fluxos de avaliação no app:** fluxo genérico com insert direto em `avaliacoes` e fluxo via RPC `avaliar_empresa`; estados de botão/banner divergem entre eles.
6. **Sincronização:** lista de vagas, check-in, encerramento, indicadores, ranking, notificações e botão de avaliar podem divergir entre sessões/janelas do mesmo usuário.
7. **Sessão:** sessão pode parecer logada e estar inválida para escrita; recarregar pode derrubar a sessão.
8. **Check-in:** depende de QR/câmera, sem alternativa manual visível.

## Fases planejadas

- **Fase 0 — preparação (esta etapa):** backup local do repositório, branch separada, documentação. Sem publicar, sem merge, sem alterar Supabase e sem corrigir código.
- **Fase 1 — fechar a avaliação cega no Supabase:** mesma regra cega na view da empresa; restringir leitura pública; médias e ranking só com avaliações reveladas; revisar funções e permissões das views; manter uma avaliação por contratação e lado.
- **Fase 2 — unificar o fluxo no app:** um único caminho de avaliação por lado, estado "aguardando a outra parte", botão da empresa visível, notificação abrindo a avaliação pendente, prazo único de 72 horas.
- **Fase 3 — ranking e sincronização:** fonte única de nota/eventos/presença/posição, desempate estável, ADM e dados de teste fora dos rankings reais, atualização sem reload.
- **Fase 4 — presença e operação:** alternativa ao QR, check-in/check-out visíveis nos dois lados, regras de contestação, detalhe completo da contratação.
- **Fase 5 — validação antes de piloto:** roteiro completo com contas controladas.

## Testes de aceite principais

1. Só o profissional avalia: a empresa não vê nota nem comentário, a média dela não muda e o ranking não muda.
2. Depois a empresa avalia: as duas avaliações aparecem para os dois lados.
3. Nenhum lado consegue duplicar a avaliação pela interface nem ler avaliação ainda oculta.
4. Vaga nova aparece para o profissional sem recarregar a página.
5. Nota, eventos, presença e posição são iguais em Início, Perfil e Ranking depois da revelação.
6. Repetir o cenário com prazo de 72 horas vencido de apenas um lado, em ambiente de teste.

## Pendências antes de qualquer correção

- Exportar e versionar as definições atuais do Supabase (ver `supabase/README.md`).
- Confirmar se o Cloudflare Pages publica automaticamente a partir deste repositório e de qual branch.
- Definir contas controladas de teste (profissional, empresa e ADM).
- Preparar roteiro de volta atrás caso uma correção quebre login, vaga, contratação ou avaliação.
- Aprovação de Carlos, separadamente, para: alterar o Supabase, mergear na `main` e publicar.
