# Controle de Ponto: passo a passo

Leva uns 20 minutos, sem custo nenhum.

## 1. Criar o banco (Supabase)
1. Entre em https://supabase.com e crie uma conta (pode ser com o GitHub).
2. Clique em **New project**, dê um nome (ex.: `ponto`), crie uma senha para o banco e escolha a região **South America (São Paulo)**.
3. Quando o projeto terminar de criar, abra **SQL Editor > New query**, cole todo o conteúdo de `schema.sql` e clique em **Run**. A mensagem "Success" indica que deu certo.
4. Em **Authentication > Users > Add user > Create new user**, crie o seu login de gestor (e-mail e senha) e marque "Auto confirm user".
5. Em **Authentication > Sign In / Providers**, desative **Allow new users to sign up**. Assim ninguém além de você consegue criar um login de gestor.
6. Em **Project Settings > API**, copie a **Project URL** e a chave **anon public**.

## 2. Configurar o app
Abra o arquivo `config.js` no Bloco de Notas e cole a Project URL e a Publishable key entre os apóstrofos, cada uma numa linha só:
```
url: 'https://SEU-PROJETO.supabase.co',
key: 'sb_publishable_...'
```
A URL termina em `.supabase.co`, sem o `/rest/v1/` do final. Como os dados ficam no `config.js`, você pode trocar o `index.html` nas atualizações sem precisar colar a chave de novo.
(A chave anon pode ficar no site sem problema: os funcionários só conseguem bater ponto com o PIN, e só o gestor logado lê os dados.)

## 3. Publicar (GitHub Pages)
1. No GitHub, crie um repositório novo (ex.: `ponto`) e suba os arquivos: `index.html`, `config.js`, `manifest.json`, `sw.js`, `icon-192.png` e `icon-512.png`.
2. Vá em **Settings > Pages**, em Source escolha **Deploy from a branch**, depois a branch **main** e a pasta **/ (root)**, e clique em Save.
3. Depois de 1 ou 2 minutos o link fica pronto, no formato `https://SEU-USUARIO.github.io/ponto/`.

## 4. Usar
- **Painel do gestor:** abra `.../ponto/#gestor` e entre com o login criado no passo 1.4.
  - **Empresa:** coloque o nome da empresa. Estando dentro da empresa, toque em "Usar minha localização atual" e salve.
  - **Funcionários:** cadastre cada funcionário com as horas de cada dia, o almoço, a tolerância e o PIN.
- **Funcionário (celular):** abra o link e use "Adicionar à tela inicial". Na primeira vez digite o PIN e marque "Lembrar neste aparelho". Se quiser, marque também "Bater automaticamente ao abrir": a partir daí, basta abrir o app, esperar 3 segundos e o ponto é registrado.
- **PC compartilhado:** deixe a tela de ponto aberta. Cada funcionário digita o próprio PIN e o app volta sozinho para o teclado.

## Aparência (logo, cor e tema)
- No painel, abra **Empresa e aparência**. Lá você sobe o logo (de preferência um PNG com fundo transparente), escolhe a cor da empresa e clica em **Salvar aparência**. Logo e cor passam a valer em todos os aparelhos.
- Se o logo for escuro, marque a opção "fundo branco atrás do logo" para ele aparecer também no tema escuro.
- O tema **claro, escuro ou automático** é escolhido em cada aparelho, pelo botão redondo no topo. No automático, o app segue o modo do celular ou do PC.
- Se o banco já estava criado, rode o `schema.sql` inteiro de novo: ele só acrescenta o que falta e não apaga dados.

## Fiscal de horas (link `#fiscal`)
- No painel, em **Funcionários**, edite a pessoa e escolha **Função no app: Fiscal de horas**. Crie para ela um PIN de **6 números**.
- O fiscal abre o link do ponto com `#fiscal` no final (o link aparece em **Empresa e aparência**) e entra com o PIN.
- **Dia a dia:** mostra quem chegou, saiu para o almoço, voltou e foi embora, com os horários. Dá para ver os dias anteriores pelas setas.
- **Histórico:** ele escolhe o funcionário e vê o banco de horas e os meses anteriores.
- **Ajustar horas:** escolhe adicionar ou retirar, a quantidade de horas, o dia e o motivo. Ele só pode desfazer os ajustes que ele mesmo fez.
- O fiscal não vê GPS nem anexos e não mexe em batidas, cadastros ou configurações.
- Tudo o que o fiscal fizer, inclusive nas horas dele mesmo, aparece para você na aba **Alterações**, com um contador de novidades.
- O fiscal continua batendo ponto normalmente, com o mesmo PIN. No app instalado, depois do PIN aparece para ele o botão **Abrir fiscal de horas**.

## Férias, folga e atestado
- Em **Espelho e banco**, clique em **+ Férias, folga ou atestado**. Escolha o tipo e as datas e, se quiser, anexe o PDF ou a foto do atestado.
- Férias, folga e atestado: o dia fica zerado e não conta como falta.
- Folga pelo banco de horas: o dia desconta do banco.
- Para abrir o anexo ou excluir o lançamento, toque no selo do dia (por exemplo, "Atestado").

## Relatório de horas (PDF)
- **Gestor:** em **Espelho e banco**, clique em **Relatório PDF** a qualquer momento e para qualquer mês. Dá para gerar de um funcionário ou de todos, um por página.
- **Fiscal:** o botão **Imprimir relatório de horas** aparece só no fechamento, dos 3 últimos dias do mês até o dia 10 do mês seguinte.
- **Folha 1:** o mês inteiro (todos os dias com entrada, almoço, volta, saída e observações), os totais, o banco de horas e as assinaturas.
- **Folha 2:** só aparece se houver ajustes de horas, férias, folgas ou atestados no mês, com os detalhes.
- **Depois:** cada atestado numa folha inteira, como cópia, com o mesmo cabeçalho. Vale para foto ou PDF; do PDF sai a primeira página.
- Para salvar, toque em **Imprimir ou salvar PDF** e escolha "Salvar como PDF".

## Feriados (aba Feriados)
- A aba mostra um calendário que abre no mês atual. Use as setas para trocar de mês e o seletor para trocar de ano. O nome do feriado aparece dentro do dia, e é só tocar no dia para mudar como ele fica.
- Entram sozinhos os feriados nacionais, o de São Paulo (9 de julho) e os da capital (25 de janeiro e Corpus Christi).
- Para cada dia, você escolhe como fica:
  - **Folga abonada:** o dia fica zerado, e quem trabalhar ganha as horas no banco.
  - **Meio período:** conta metade da jornada do dia.
  - **Folga pelo banco:** desconta do banco de horas.
  - **Dia normal:** conta como qualquer dia de trabalho.
- Os pontos facultativos (Carnaval, Quarta de Cinzas, vésperas de Natal e Ano Novo) vêm como "A decidir" e contam como dia normal até você escolher.
- O botão **+ Emenda ou folga da empresa** serve para emendas de feriado e folgas que a empresa der.
- Quem trabalhar num sábado ou numa folga abonada ganha as horas no banco automaticamente.

## Pedido de ajuste (funcionário)
- Depois do PIN, o funcionário toca em **Pedir ajuste** (a observação é opcional) e escolhe o que aconteceu: esqueci de bater, saí ou cheguei com autorização, hora extra ou outro.
- Se ficou faltando uma batida nos últimos dias, o app avisa o funcionário.
- Você responde na aba **Pedidos** (o contador vermelho mostra quantos estão esperando), e o fiscal responde na tela Dia a dia.
- "Esqueci de bater" aprovado lança a batida. Os outros tipos viram adição ou retirada de horas.
- O que o fiscal decidir aparece na aba Alterações. O funcionário vê a resposta em **Ver meu banco de horas**.

## Batidas esquecidas
- Na aba **Agora** aparece um aviso com quem ficou com batida faltando nos últimos 7 dias, e um botão para lançar a batida que faltou.

## Ícone do app
- São dois arquivos PNG quadrados, com fundo cheio e sem transparência: `icon-512.png` (512 × 512) e `icon-192.png` (192 × 192).
- Deixe o desenho no centro, ocupando uns 70% da imagem, porque o Android corta as bordas.
- Para trocar, suba os dois no GitHub com esses mesmos nomes.

## Foto e cor
- **Foto:** o próprio funcionário pode trocar a dele: depois do PIN, é só tocar na foto (no lápis) e escolher outra. Você também pode trocar em **Funcionários › Editar › Escolher foto**. Ela aparece no ponto, no painel e no app do fiscal.
- **Cor e tema:** cada pessoa escolhe a cor do app e o modo claro, escuro ou automático na **engrenagem** do topo. Vale só para o aparelho dela, e a cor da empresa continua sendo o padrão.

## Banco de horas do funcionário
Depois de digitar o PIN, o funcionário toca em **Ver meu banco de horas** e vê o saldo acumulado, o total do mês e as batidas de cada dia, só os dele. Ele pode voltar aos meses anteriores pelas setas.

## Como o sistema conta as horas
- A sequência das batidas é: entrada, saída para o almoço, volta do almoço e saída. Batidas extras seguem alternando entre entrada e saída.
- O horário registrado é o do servidor (horário de Brasília). Mudar a hora do celular não altera nada.
- Saldo do dia = horas trabalhadas − horas previstas. Diferenças de até X minutos (a tolerância) contam como zero.
- Um dia de trabalho sem nenhuma batida conta como falta, com saldo negativo.
- **Feriado ou atestado:** use "+ Ajuste" e some as horas previstas daquele dia.
- **Esquecimento:** use "+ Batida manual" e informe o motivo. Essas batidas aparecem com * no espelho.

## Limitações
- Serve como controle interno. Para valer como ponto oficial pela Portaria 671 (REP-P), o software precisaria de registro no INPI e de comprovante assinado.
- O PIN fica salvo no aparelho quando você marca "lembrar". Use isso só em celular pessoal.
- Depois de 20 PINs errados em 5 minutos, o sistema bloqueia novas tentativas por 5 minutos.
- No plano grátis, o Supabase pausa o projeto depois de 7 dias sem nenhum uso.
