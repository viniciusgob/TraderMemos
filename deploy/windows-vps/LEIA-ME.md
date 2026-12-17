# TraderMemos na VPS Windows + sincronização com o MT5

O pacote roda o TraderMemos na mesma VPS do MetaTrader 5. Um serviço MQL5
(`TraderMemosSync`) envia para ele as posições fechadas e os depósitos e saques
de cada conta. Nada fica exposto na internet por padrão.

```
MT5 (cada terminal/login) ──WebRequest──▶ API 127.0.0.1:8080 ◀── Caddy 127.0.0.1:3000 ◀── navegador
```

## 1. Instalar o TraderMemos

1. Copie `TraderMemos-windows.zip` para a VPS (arraste para a janela da Área de
   Trabalho Remota) e extraia.
2. Abra o **PowerShell como Administrador** na pasta extraída e rode:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   ```
   Ele instala em `C:\TraderMemos`, gera o `.env` com uma chave JWT aleatória e
   registra duas tarefas (`TraderMemos API` e `TraderMemos Web`) que sobem com o
   Windows e reiniciam sozinhas se caírem.
3. No navegador da VPS, abra **http://127.0.0.1:3000** e crie sua conta no
   assistente. Depois troque o idioma em Configurações › Geral.
4. Em **Configurações › API**, gere um token (sem expiração) e copie o
   `tm_pat_…`. Ele só aparece uma vez.

Banco de dados: `C:\TraderMemos\data\tradermemos.db`. Ele recebe backup diário
em `data\backups`, com as últimas 14 cópias. Logs ficam em `C:\TraderMemos\logs`.

Para atualizar, rode o `install.ps1` de um pacote novo. O `.env` e o banco são
mantidos.

## 2. Instalar o sincronizador em cada MT5

Faça isto em **cada terminal** MT5 da VPS (Tickmill demo, Exness demo, Exness
Cent...). Cada login vira uma conta separada no TraderMemos, criada
automaticamente com o nome `MT5 <login> · <servidor>`.

1. No MT5: **Arquivo › Abrir pasta de dados**, entre em `MQL5\Services` e copie
   `TraderMemosSync.ex5` (ou o `.mq5`, e compile no MetaEditor) de
   `C:\TraderMemos\mql5\Services\`.
2. **Ferramentas › Opções › Expert Advisors**: marque *Permitir WebRequest para
   as URLs listadas* e adicione `http://127.0.0.1:8080`.
3. **Navegador › Serviços** (atualize se não aparecer) › botão direito em
   `TraderMemosSync` › **Adicionar serviço**:
   - `Token`: o `tm_pat_…` do passo 1.4
   - os demais parâmetros podem ficar no padrão
4. Clique com o botão direito no serviço › **Iniciar**. Na aba **Diário**
   aparece `TraderMemosSync: iniciado` e, na primeira rodada, o envio de todo o
   histórico.

O serviço continua rodando com o terminal aberto (inclusive depois de
reiniciar o MT5), independente de gráficos e dos seus EAs.

### Parâmetros

| Parâmetro | Padrão | O que faz |
|---|---|---|
| `InpApiUrl` | `http://127.0.0.1:8080` | Endereço da API |
| `InpToken` | — | Token pessoal do TraderMemos |
| `InpIntervalSec` | 60 | Intervalo entre sincronizações |
| `InpHistoryDays` | 3650 | Quanto histórico enviar na primeira vez |
| `InpServerTZ` | `auto` | Fuso do servidor. `auto` detecta: GMT+2/+3 → `Europe/Athens` (Tickmill), GMT+0 → `UTC` (Exness) |
| `InpAccountName` | vazio | Nome da conta no TraderMemos (vazio = `MT5 <login> · <servidor>`) |
| `InpSyncCash` | true | Envia depósitos, saques, taxas e correções |

### Como os dados são enviados

- Só vão **posições totalmente fechadas**. Um fechamento parcial espera a
  posição zerar e cada saída vira um trade no diário.
- O **P&L bate com o MT5** na moeda da conta, inclusive em contas Cent (USC) e
  pares cruzados. O multiplicador de cada linha vem do lucro real do deal.
- Comissão vai como comissão. Swap e taxas vão como custos.
- Reenviar é seguro: a API ignora execuções e movimentações que já existem. Se
  você apagar a conta no TraderMemos, o serviço recria a conta e reenvia tudo.
- O estado fica em `Common\Files\TraderMemosSync\<login>.txt`. Apague esse
  arquivo para forçar um reenvio completo.

## Acessar o diário de fora da VPS

Por padrão a interface só escuta em `127.0.0.1` dentro da VPS. Opções, da mais
segura para a menos segura:

1. **Pela própria Área de Trabalho Remota**, no navegador da VPS.
2. **Túnel SSH** a partir do seu computador (requer OpenSSH Server na VPS):
   `ssh -L 3000:127.0.0.1:3000 usuario@IP-DA-VPS` e abra http://localhost:3000.
3. **Tailscale** na VPS e no seu computador. Troque `TM_WEB_ADDR` no `.env`
   para `:3000` e acesse pelo IP da rede Tailscale.
4. **Porta aberta na internet**: `install.ps1 -OpenFirewall`. Qualquer pessoa
   alcança a tela de login; use senha forte, ative 2FA e prefira colocar HTTPS
   na frente.

## Desinstalar

```powershell
powershell -ExecutionPolicy Bypass -File C:\TraderMemos\uninstall.ps1            # mantém os dados
powershell -ExecutionPolicy Bypass -File C:\TraderMemos\uninstall.ps1 -DeleteData
```
