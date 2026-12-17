//+------------------------------------------------------------------+
//| TraderMemosSync.mq5                                              |
//| Serviço MT5: envia as posições fechadas e os depósitos/saques     |
//| da conta logada para a API do TraderMemos.                        |
//|                                                                  |
//| - Uma conta no TraderMemos por login do MT5, criada sozinha.      |
//| - Só envia posições totalmente fechadas, uma linha por saída      |
//|   (fechamentos parciais viram linhas separadas).                  |
//| - O multiplicador de cada linha é calculado do lucro real do      |
//|   deal (DEAL_PROFIT), então o P&L no TraderMemos bate com o MT5   |
//|   na moeda da conta (USD, USC, ...), inclusive em pares cruzados. |
//| - Reenvios são seguros: a API descarta execuções duplicadas.      |
//|                                                                  |
//| Instalação: copie para MQL5\Services, compile no MetaEditor,      |
//| libere a URL em Ferramentas > Opções > Expert Advisors >          |
//| "Permitir WebRequest para as URLs listadas" e adicione o serviço  |
//| no Navegador > Serviços (botão direito > Adicionar serviço).      |
//+------------------------------------------------------------------+
#property service
#property copyright "TraderMemos"
#property version   "1.00"
#property description "Sincroniza trades fechados e movimentações de caixa com o TraderMemos."

input string InpApiUrl      = "http://127.0.0.1:8080"; // URL da API (sem /api/v1)
input string InpToken       = "";                      // Token de acesso pessoal (tm_pat_...)
input int    InpIntervalSec = 60;                      // Intervalo entre sincronizações (s)
input int    InpHistoryDays = 3650;                    // Histórico na primeira sincronização (dias)
input string InpServerTZ    = "auto";                  // Fuso do servidor: auto, Europe/Athens, UTC...
input string InpAccountName = "";                      // Nome da conta (vazio = MT5 <login> · <servidor>)
input bool   InpSyncCash    = true;                    // Enviar depósitos, saques e ajustes

#define STATE_DIR "TraderMemosSync"

//--- estado persistido por login (pasta Common\Files\TraderMemosSync)
struct SyncState
  {
   datetime          lastTrade;   // maior horário de fechamento já enviado (hora do servidor)
   datetime          lastCash;    // maior horário de movimentação de caixa já enviada
   string            accountId;   // id da conta no TraderMemos
  };

//+------------------------------------------------------------------+
//| Utilidades                                                       |
//+------------------------------------------------------------------+
string BaseUrl()
  {
   string u = InpApiUrl;
   StringTrimRight(u);
   StringTrimLeft(u);
   while(StringLen(u) > 0 && StringGetCharacter(u, StringLen(u) - 1) == '/')
      u = StringSubstr(u, 0, StringLen(u) - 1);
   return u;
  }

string StatePath(const long login)
  {
   return STATE_DIR + "\\" + IntegerToString(login) + ".txt";
  }

void LoadState(const long login, SyncState &st)
  {
   st.lastTrade = 0;
   st.lastCash  = 0;
   st.accountId = "";
   int h = FileOpen(StatePath(login), FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON);
   if(h == INVALID_HANDLE)
      return;
   while(!FileIsEnding(h))
     {
      string line = FileReadString(h);
      int eq = StringFind(line, "=");
      if(eq < 1)
         continue;
      string k = StringSubstr(line, 0, eq);
      string v = StringSubstr(line, eq + 1);
      if(k == "last_trade")
         st.lastTrade = (datetime)StringToInteger(v);
      else
         if(k == "last_cash")
            st.lastCash = (datetime)StringToInteger(v);
         else
            if(k == "account_id")
               st.accountId = v;
     }
   FileClose(h);
  }

void SaveState(const long login, const SyncState &st)
  {
   FolderCreate(STATE_DIR, FILE_COMMON);
   int h = FileOpen(StatePath(login), FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON);
   if(h == INVALID_HANDLE)
     {
      PrintFormat("TraderMemosSync: não consegui gravar o estado (%d)", GetLastError());
      return;
     }
   FileWriteString(h, "last_trade=" + IntegerToString((long)st.lastTrade) + "\r\n");
   FileWriteString(h, "last_cash=" + IntegerToString((long)st.lastCash) + "\r\n");
   FileWriteString(h, "account_id=" + st.accountId + "\r\n");
   FileClose(h);
  }

//--- string -> bytes UTF-8 sem o terminador nulo
void ToUtf8(const string s, uchar &out[])
  {
   int n = StringToCharArray(s, out, 0, WHOLE_ARRAY, CP_UTF8);
   if(n > 0 && out[n - 1] == 0)
      ArrayResize(out, n - 1);
  }

string JsonEscape(const string s)
  {
   string r = s;
   StringReplace(r, "\\", "\\\\");
   StringReplace(r, "\"", "\\\"");
   StringReplace(r, "\r", " ");
   StringReplace(r, "\n", " ");
   StringReplace(r, "\t", " ");
   return r;
  }

//--- lê "key":"valor" de um objeto JSON simples
string JsonString(const string json, const string key)
  {
   string pat = "\"" + key + "\"";
   int p = StringFind(json, pat);
   if(p < 0)
      return "";
   p = StringFind(json, ":", p + StringLen(pat));
   if(p < 0)
      return "";
   p++;
   int n = StringLen(json);
   while(p < n && (StringGetCharacter(json, p) == ' ' || StringGetCharacter(json, p) == '\t'))
      p++;
   if(p >= n || StringGetCharacter(json, p) != '"')
      return "";
   p++;
   string out = "";
   while(p < n)
     {
      ushort c = StringGetCharacter(json, p);
      if(c == '\\' && p + 1 < n)
        {
         ushort e = StringGetCharacter(json, p + 1);
         if(e == 'n')
            out += "\n";
         else
            if(e == 't')
               out += "\t";
            else
               out += ShortToString(e);
         p += 2;
         continue;
        }
      if(c == '"')
         break;
      out += ShortToString(c);
      p++;
     }
   return out;
  }

//--- lê "key": número de um objeto JSON simples
long JsonInt(const string json, const string key)
  {
   string pat = "\"" + key + "\"";
   int p = StringFind(json, pat);
   if(p < 0)
      return 0;
   p = StringFind(json, ":", p + StringLen(pat));
   if(p < 0)
      return 0;
   return StringToInteger(StringSubstr(json, p + 1, 24));
  }

//--- separa os objetos do primeiro nível de um array JSON
int JsonObjects(const string json, string &objs[])
  {
   ArrayResize(objs, 0);
   int n = StringLen(json), depth = 0, start = -1;
   bool inStr = false;
   for(int i = 0; i < n; i++)
     {
      ushort c = StringGetCharacter(json, i);
      if(inStr)
        {
         if(c == '\\')
            i++;
         else
            if(c == '"')
               inStr = false;
         continue;
        }
      if(c == '"')
         inStr = true;
      else
         if(c == '{')
           {
            if(depth == 0)
               start = i;
            depth++;
           }
         else
            if(c == '}')
              {
               depth--;
               if(depth == 0 && start >= 0)
                 {
                  int k = ArraySize(objs);
                  ArrayResize(objs, k + 1);
                  objs[k] = StringSubstr(json, start, i - start + 1);
                  start = -1;
                 }
              }
     }
   return ArraySize(objs);
  }

//--- datetime -> "YYYY.MM.DD HH:MM:SS"
string MtTime(const datetime t)
  {
   return TimeToString(t, TIME_DATE | TIME_SECONDS);
  }

//--- datetime (UTC) -> RFC 3339
string IsoUtc(const datetime t)
  {
   string s = TimeToString(t, TIME_DATE | TIME_SECONDS);
   StringReplace(s, ".", "-");
   StringReplace(s, " ", "T");
   return s + "Z";
  }

string Num(const double v, const int digits)
  {
   return DoubleToString(v, digits);
  }

//--- diferença hora do servidor - UTC, arredondada para 30 min
int ServerOffsetSec()
  {
   long d = (long)(TimeTradeServer() - TimeGMT());
   return (int)(MathRound(d / 1800.0) * 1800);
  }

//--- fuso IANA para ler os horários do servidor
string ServerTZ()
  {
   if(InpServerTZ != "" && InpServerTZ != "auto")
      return InpServerTZ;
   int off = ServerOffsetSec();
   if(off == 0)
      return "UTC";
   if(off == 7200 || off == 10800)
      return "Europe/Athens"; // convenção GMT+2/+3 com horário de verão de NY
   if(off % 3600 == 0)
     {
      int h = off / 3600;     // Etc/GMT tem o sinal invertido
      return (h > 0) ? "Etc/GMT-" + IntegerToString(h) : "Etc/GMT+" + IntegerToString(-h);
     }
   return "UTC";
  }

//+------------------------------------------------------------------+
//| HTTP                                                             |
//+------------------------------------------------------------------+
int Http(const string method, const string path, const string ctype, const uchar &body[], string &resp)
  {
   string headers = "Authorization: Bearer " + InpToken + "\r\nAccept: application/json\r\n";
   if(ctype != "")
      headers += "Content-Type: " + ctype + "\r\n";
   uchar result[];
   string rh;
   ResetLastError();
   int code = WebRequest(method, BaseUrl() + path, headers, 60000, body, result, rh);
   if(code == -1)
     {
      int err = GetLastError();
      if(err == 4014)
         PrintFormat("TraderMemosSync: libere %s em Ferramentas > Opções > Expert Advisors > Permitir WebRequest", BaseUrl());
      else
         PrintFormat("TraderMemosSync: WebRequest %s %s falhou (erro %d). A API está no ar?", method, path, err);
      resp = "";
      return -1;
     }
   resp = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   return code;
  }

int HttpJson(const string method, const string path, const string json, string &resp)
  {
   uchar body[];
   if(json != "")
      ToUtf8(json, body);
   return Http(method, path, json != "" ? "application/json" : "", body, resp);
  }

//+------------------------------------------------------------------+
//| Conta no TraderMemos                                             |
//+------------------------------------------------------------------+
string AccountDisplayName()
  {
   if(InpAccountName != "")
      return InpAccountName;
   return "MT5 " + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + " · " + AccountInfoString(ACCOUNT_SERVER);
  }

//--- procura a conta pelo nome; cria se não existir
string EnsureAccount(SyncState &st)
  {
   string resp;
   int code = HttpJson("GET", "/api/v1/accounts", "", resp);
   if(code == 401)
     {
      Print("TraderMemosSync: token recusado (401). Gere um em Configurações > API no TraderMemos.");
      return "";
     }
   if(code != 200)
     {
      if(code > 0)
         PrintFormat("TraderMemosSync: GET /accounts devolveu %d: %s", code, StringSubstr(resp, 0, 300));
      return "";
     }
   string objs[];
   int n = JsonObjects(resp, objs);
   string want = AccountDisplayName();
   for(int i = 0; i < n; i++)
     {
      string id = JsonString(objs[i], "id");
      if(id == "")
         continue;
      if(id == st.accountId || JsonString(objs[i], "name") == want)
         return id;
     }

   string json = "{\"name\":\"" + JsonEscape(want) + "\","
                 + "\"broker\":\"" + JsonEscape(AccountInfoString(ACCOUNT_COMPANY)) + "\","
                 + "\"account_type\":\"margin\","
                 + "\"base_currency\":\"" + JsonEscape(AccountInfoString(ACCOUNT_CURRENCY)) + "\","
                 + "\"starting_balance\":0}";
   code = HttpJson("POST", "/api/v1/accounts", json, resp);
   if(code != 200 && code != 201)
     {
      PrintFormat("TraderMemosSync: não consegui criar a conta (%d): %s", code, StringSubstr(resp, 0, 300));
      return "";
     }
   string id = JsonString(resp, "id");
   PrintFormat("TraderMemosSync: conta \"%s\" criada no TraderMemos (%s)", want, id);
   return id;
  }

//+------------------------------------------------------------------+
//| Trades                                                           |
//+------------------------------------------------------------------+
bool ContainsLong(const long &arr[], const long v)
  {
   for(int i = ArraySize(arr) - 1; i >= 0; i--)
      if(arr[i] == v)
         return true;
   return false;
  }

//--- valor de 1,0 de movimento de preço com 1 lote, na moeda da conta
double TickMultiplier(const string sym)
  {
   double tv = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE_PROFIT);
   if(tv <= 0)
      tv = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(tv > 0 && ts > 0)
      return tv / ts;
   double cs = SymbolInfoDouble(sym, SYMBOL_TRADE_CONTRACT_SIZE);
   return cs > 0 ? cs : 1.0;
  }

string InstrumentType(const string sym)
  {
   long mode = SymbolInfoInteger(sym, SYMBOL_TRADE_CALC_MODE);
   if(mode == SYMBOL_CALC_MODE_FOREX || mode == SYMBOL_CALC_MODE_FOREX_NO_LEVERAGE)
      return "forex";
   if(mode == SYMBOL_CALC_MODE_FUTURES || mode == SYMBOL_CALC_MODE_EXCH_FUTURES ||
      mode == SYMBOL_CALC_MODE_EXCH_FUTURES_FORTS)
      return "future";
   if(mode == SYMBOL_CALC_MODE_EXCH_STOCKS || mode == SYMBOL_CALC_MODE_EXCH_STOCKS_MOEX)
      return "stock";
   return "cfd";
  }

//--- monta o CSV (uma linha por saída) das posições fechadas depois de st.lastTrade
int BuildTradesCsv(const SyncState &st, string &csv, datetime &maxClose)
  {
   csv = "position,symbol,side,quantity,open_time,open_price,close_time,close_price,commission,swap,multiplier,instrument_type\r\n";
   maxClose = st.lastTrade;
   datetime from = (st.lastTrade > 0) ? st.lastTrade - 7 * 86400 : TimeCurrent() - (datetime)InpHistoryDays * 86400;
   if(!HistorySelect(from, TimeCurrent() + 86400))
      return 0;

   long pids[];
   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
     {
      ulong t = HistoryDealGetTicket(i);
      long type = HistoryDealGetInteger(t, DEAL_TYPE);
      long entry = HistoryDealGetInteger(t, DEAL_ENTRY);
      if(type != DEAL_TYPE_BUY && type != DEAL_TYPE_SELL)
         continue;
      if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY && entry != DEAL_ENTRY_INOUT)
         continue;
      if((datetime)HistoryDealGetInteger(t, DEAL_TIME) <= st.lastTrade)
         continue;
      long pid = HistoryDealGetInteger(t, DEAL_POSITION_ID);
      if(!ContainsLong(pids, pid))
        {
         int k = ArraySize(pids);
         ArrayResize(pids, k + 1);
         pids[k] = pid;
        }
     }

   int rows = 0;
   for(int p = 0; p < ArraySize(pids); p++)
     {
      long pid = pids[p];
      if(PositionSelectByTicket((ulong)pid))
         continue; // ainda aberta (fechamento parcial): envia quando fechar de vez
      if(!HistorySelectByPosition(pid))
         continue;

      string sym = "", side = "";
      double inVol = 0, inValue = 0, comm = 0, swap = 0, fee = 0, outVolTotal = 0;
      datetime openTime = 0, lastOut = 0;
      double outVol[], outPrice[], outProfit[];
      datetime outTime[];
      int nd = HistoryDealsTotal();
      for(int d = 0; d < nd; d++)
        {
         ulong t = HistoryDealGetTicket(d);
         long type = HistoryDealGetInteger(t, DEAL_TYPE);
         if(type != DEAL_TYPE_BUY && type != DEAL_TYPE_SELL)
            continue;
         long entry = HistoryDealGetInteger(t, DEAL_ENTRY);
         double vol = HistoryDealGetDouble(t, DEAL_VOLUME);
         double price = HistoryDealGetDouble(t, DEAL_PRICE);
         datetime tm = (datetime)HistoryDealGetInteger(t, DEAL_TIME);
         comm += HistoryDealGetDouble(t, DEAL_COMMISSION);
         swap += HistoryDealGetDouble(t, DEAL_SWAP);
         fee  += HistoryDealGetDouble(t, DEAL_FEE);
         if(sym == "")
            sym = HistoryDealGetString(t, DEAL_SYMBOL);
         if(entry == DEAL_ENTRY_IN)
           {
            if(side == "")
               side = (type == DEAL_TYPE_BUY) ? "buy" : "sell";
            if(openTime == 0 || tm < openTime)
               openTime = tm;
            inVol += vol;
            inValue += vol * price;
           }
         else
           {
            int k = ArraySize(outVol);
            ArrayResize(outVol, k + 1);
            ArrayResize(outPrice, k + 1);
            ArrayResize(outProfit, k + 1);
            ArrayResize(outTime, k + 1);
            outVol[k] = vol;
            outPrice[k] = price;
            outProfit[k] = HistoryDealGetDouble(t, DEAL_PROFIT);
            outTime[k] = tm;
            outVolTotal += vol;
            if(tm > lastOut)
               lastOut = tm;
           }
        }
      if(inVol <= 0 || outVolTotal <= 0 || side == "" || lastOut <= st.lastTrade)
         continue;

      int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
      if(digits <= 0)
         digits = 5;
      double openPrice = NormalizeDouble(inValue / inVol, digits + 2);
      double tickMult = TickMultiplier(sym);
      string itype = InstrumentType(sym);
      double dir = (side == "buy") ? 1.0 : -1.0;

      for(int k = 0; k < ArraySize(outVol); k++)
        {
         double share = outVol[k] / outVolTotal;
         double move = (outPrice[k] - openPrice) * dir;
         double mult = tickMult;
         // Multiplicador exato a partir do lucro real do deal, quando o sinal confere.
         if(MathAbs(move) > 1e-12 && outVol[k] > 0)
           {
            double m = outProfit[k] / (move * outVol[k]);
            if(m > 0)
               mult = m;
           }
         csv += IntegerToString(pid) + "," + sym + "," + side + "," + Num(outVol[k], 2) + ","
                + MtTime(openTime) + "," + Num(openPrice, digits + 2) + ","
                + MtTime(outTime[k]) + "," + Num(outPrice[k], digits) + ","
                + Num(MathAbs(comm) * share, 4) + "," + Num((swap + fee) * share, 4) + ","
                + Num(mult, 8) + "," + itype + "\r\n";
         rows++;
        }
      if(lastOut > maxClose)
         maxClose = lastOut;
     }
   return rows;
  }

bool UploadTrades(SyncState &st, const long login)
  {
   string csv;
   datetime maxClose;
   int rows = BuildTradesCsv(st, csv, maxClose);
   if(rows == 0)
      return true;

   string mapping = "{\"symbol\":\"symbol\",\"side\":\"side\",\"quantity\":\"quantity\","
                    "\"open_time\":\"open_time\",\"open_price\":\"open_price\","
                    "\"close_time\":\"close_time\",\"close_price\":\"close_price\","
                    "\"commission\":\"commission\",\"swap\":\"swap\","
                    "\"multiplier\":\"multiplier\",\"instrument_type\":\"instrument_type\"}";
   string boundary = "----TraderMemosSync" + IntegerToString(GetTickCount());
   string b = "";
   b += "--" + boundary + "\r\nContent-Disposition: form-data; name=\"account_id\"\r\n\r\n" + st.accountId + "\r\n";
   b += "--" + boundary + "\r\nContent-Disposition: form-data; name=\"column_mapping\"\r\n\r\n" + mapping + "\r\n";
   b += "--" + boundary + "\r\nContent-Disposition: form-data; name=\"source_tz\"\r\n\r\n" + ServerTZ() + "\r\n";
   b += "--" + boundary + "\r\nContent-Disposition: form-data; name=\"file\"; filename=\"mt5-"
        + IntegerToString(login) + ".csv\"\r\nContent-Type: text/csv\r\n\r\n" + csv + "\r\n";
   b += "--" + boundary + "--\r\n";

   uchar body[];
   ToUtf8(b, body);
   string resp;
   int code = Http("POST", "/api/v1/imports/commit", "multipart/form-data; boundary=" + boundary, body, resp);
   if(code != 200)
     {
      if(code > 0)
         PrintFormat("TraderMemosSync: importação recusada (%d): %s", code, StringSubstr(resp, 0, 400));
      return false;
     }
   PrintFormat("TraderMemosSync: %d linha(s) enviadas -> %d execuções novas, %d já existentes",
               rows, (int)JsonInt(resp, "inserted"), (int)JsonInt(resp, "skipped"));
   st.lastTrade = maxClose;
   return true;
  }

//+------------------------------------------------------------------+
//| Caixa (depósitos, saques, taxas, ajustes)                        |
//+------------------------------------------------------------------+
bool UploadCash(SyncState &st)
  {
   datetime from = (st.lastCash > 0) ? st.lastCash - 86400 : TimeCurrent() - (datetime)InpHistoryDays * 86400;
   if(!HistorySelect(from, TimeCurrent() + 86400))
      return false;

   ulong tickets[];
   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
     {
      ulong t = HistoryDealGetTicket(i);
      long type = HistoryDealGetInteger(t, DEAL_TYPE);
      if(type != DEAL_TYPE_BALANCE && type != DEAL_TYPE_CHARGE && type != DEAL_TYPE_CORRECTION)
         continue;
      if((datetime)HistoryDealGetInteger(t, DEAL_TIME) <= st.lastCash)
         continue;
      int k = ArraySize(tickets);
      ArrayResize(tickets, k + 1);
      tickets[k] = t;
     }
   if(ArraySize(tickets) == 0)
      return true;

   // Lista o que já existe para nunca duplicar (a nota guarda o ticket do deal).
   string existing;
   if(HttpJson("GET", "/api/v1/cash-transactions?account_id=" + st.accountId, "", existing) != 200)
      return false;

   int offset = ServerOffsetSec();
   string currency = AccountInfoString(ACCOUNT_CURRENCY);
   datetime newest = st.lastCash;
   int sent = 0;
   for(int i = 0; i < ArraySize(tickets); i++)
     {
      ulong t = tickets[i];
      long type = HistoryDealGetInteger(t, DEAL_TYPE);
      double amount = HistoryDealGetDouble(t, DEAL_PROFIT);
      datetime tm = (datetime)HistoryDealGetInteger(t, DEAL_TIME);
      string note = "MT5 deal #" + IntegerToString((long)t);
      // A nota é "MT5 deal #<ticket>" seguida de espaço ou aspas: evita confundir #55 com #555.
      if(StringFind(existing, note + " ") >= 0 || StringFind(existing, note + "\"") >= 0)
        {
         if(tm > newest)
            newest = tm;
         continue;
        }
      string kind = "adjustment";
      if(type == DEAL_TYPE_BALANCE)
         kind = (amount >= 0) ? "deposit" : "withdrawal";
      else
         if(type == DEAL_TYPE_CHARGE)
            kind = "fee";
      string comment = HistoryDealGetString(t, DEAL_COMMENT);
      if(comment != "")
         note += " " + comment;
      string json = "{\"account_id\":\"" + st.accountId + "\",\"type\":\"" + kind + "\","
                    + "\"amount\":" + Num(amount, 2) + ",\"currency\":\"" + JsonEscape(currency) + "\","
                    + "\"occurred_at\":\"" + IsoUtc(tm - offset) + "\",\"note\":\"" + JsonEscape(note) + "\"}";
      string resp;
      int code = HttpJson("POST", "/api/v1/cash-transactions", json, resp);
      if(code != 200 && code != 201)
        {
         PrintFormat("TraderMemosSync: movimentação %s recusada (%d): %s", note, code, StringSubstr(resp, 0, 300));
         break;
        }
      sent++;
      if(tm > newest)
         newest = tm;
     }
   if(sent > 0)
      PrintFormat("TraderMemosSync: %d movimentação(ões) de caixa enviadas", sent);
   st.lastCash = newest;
   return true;
  }

//+------------------------------------------------------------------+
//| Laço do serviço                                                  |
//+------------------------------------------------------------------+
void SyncOnce()
  {
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   if(login <= 0 || !TerminalInfoInteger(TERMINAL_CONNECTED))
      return;

   SyncState st;
   LoadState(login, st);
   string id = EnsureAccount(st);
   if(id == "")
      return;
   if(id != st.accountId)
     {
      // Conta nova ou recriada no TraderMemos: reenvia o histórico todo.
      st.accountId = id;
      st.lastTrade = 0;
      st.lastCash = 0;
     }
   UploadTrades(st, login);
   if(InpSyncCash)
      UploadCash(st);
   SaveState(login, st);
  }

void OnStart()
  {
   if(InpToken == "")
     {
      Print("TraderMemosSync: preencha o parâmetro Token (Configurações > API no TraderMemos).");
      return;
     }
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("TraderMemosSync: aviso - conta netting; viradas de mão (INOUT) são aproximadas.");
   PrintFormat("TraderMemosSync: iniciado (API %s, a cada %ds, fuso %s)", BaseUrl(), InpIntervalSec, ServerTZ());

   int interval = MathMax(InpIntervalSec, 10) * 1000;
   while(!IsStopped())
     {
      SyncOnce();
      for(int waited = 0; waited < interval && !IsStopped(); waited += 500)
         Sleep(500);
     }
   Print("TraderMemosSync: parado.");
  }
//+------------------------------------------------------------------+
