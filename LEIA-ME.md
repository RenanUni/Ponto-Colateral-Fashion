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
- Se você já tinha rodado o `schema.sql`, rode de novo: o arquivo só adiciona as colunas novas e não apaga nada.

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
