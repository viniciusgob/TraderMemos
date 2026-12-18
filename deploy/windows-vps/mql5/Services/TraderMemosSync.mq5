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
//| - Drawdown (MAE) e pico (MFE) de cada trade calculados pelos      |
//|   ticks da corretora e gravados no diário do trade.              |
//|                                                                  |
//| Instalação: copie para MQL5\Services, compile no MetaEditor,      |
//| libere a URL em Ferramentas > Opções > Expert Advisors >          |
//| "Permitir WebRequest para as URLs listadas" e adicione o serviço  |
//| no Navegador > Serviços (botão direito > Adicionar serviço).      |
//+------------------------------------------------------------------+
#property service
#property copyright "TraderMemos"
#property version   "1.10"
#property description "Sincroniza trades fechados e movimentações de caixa com o TraderMemos."

input string InpApiUrl      = "http://127.0.0.1:8080"; // URL da API (sem /api/v1)
input string InpToken       = "";                      // Token de acesso pessoal (tm_pat_...)
input int    InpIntervalSec = 60;                      // Intervalo entre sincronizações (s)
input int    InpHistoryDays = 3650;                    // Histórico na primeira sincronização (dias)
input string InpServerTZ    = "auto";                  // Fuso do servidor: auto, Europe/Athens, UTC...
input string InpAccountName = "";                      // Nome da conta (vazio = MT5 <login> · <servidor>)
input bool   InpSyncCash    = true;                    // Enviar depósitos, saques e ajustes
input bool   InpSyncExcursion = true;                  // Calcular drawdown (MAE/MFE) pelos ticks

#define STATE_DIR "TraderMemosSync"

//--- estado persistido por login (pasta Common\Files\TraderMemosSync)
struct SyncState
  {
   datetime          lastTrade;   // maior horário de fechamento já enviado (hora do servidor)
   datetime          lastCash;    // maior horário de movimentação de caixa já enviada
   string            accountId;   // id da conta no TraderMemos
   bool              excursionDone; // drawdown dos trades antigos já calculado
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
   st.excursionDone = false;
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
            else
               if(k == "excursion_done")
                  st.excursionDone = (v == "1");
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
   FileWriteString(h, "excursion_done=" + (st.excursionDone ? "1" : "0") + "\r\n");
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
int Http(const string method, const string path, const string ctype, const uchar &body[], string &resp, const string extraHeaders = "")
  {
   string headers = "Authorization: Bearer " + InpToken + "\r\nAccept: application/json\r\n";
   if(ctype != "")
      headers += "Content-Type: " + ctype + "\r\n";
   headers += extraHeaders;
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

//--- uma linha do CSV: uma saída (total ou parcial) de uma posição fechada
struct TradeRow
  {
   long              pid;
   string            sym;
   string            side;
   string            itype;
   int               digits;
   double            vol;
   double            openPrice;
   double            closePrice;
   double            mult;
   double            comm;
   double            swapfee;
   datetime          openTime;
   datetime          closeTime;
   long              openMsc;
   long              closeMsc;
   datetime          posLastOut;  // último fechamento da posição inteira
  };

//--- posições totalmente fechadas, com algum fechamento depois de minLastOut
int CollectRows(const datetime from, const datetime minLastOut, TradeRow &rows[])
  {
   ArrayResize(rows, 0);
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
      if((datetime)HistoryDealGetInteger(t, DEAL_TIME) <= minLastOut)
         continue;
      long pid = HistoryDealGetInteger(t, DEAL_POSITION_ID);
      if(!ContainsLong(pids, pid))
        {
         int k = ArraySize(pids);
         ArrayResize(pids, k + 1);
         pids[k] = pid;
        }
     }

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
      long openMsc = 0;
      double outVol[], outPrice[], outProfit[];
      datetime outTime[];
      long outMsc[];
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
         long msc = HistoryDealGetInteger(t, DEAL_TIME_MSC);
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
              {
               openTime = tm;
               openMsc = msc;
              }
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
            ArrayResize(outMsc, k + 1);
            outVol[k] = vol;
            outPrice[k] = price;
            outProfit[k] = HistoryDealGetDouble(t, DEAL_PROFIT);
            outTime[k] = tm;
            outMsc[k] = msc;
            outVolTotal += vol;
            if(tm > lastOut)
               lastOut = tm;
           }
        }
      if(inVol <= 0 || outVolTotal <= 0 || side == "" || lastOut <= minLastOut)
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
         int n = ArraySize(rows);
         ArrayResize(rows, n + 1);
         rows[n].pid = pid;
         rows[n].sym = sym;
         rows[n].side = side;
         rows[n].itype = itype;
         rows[n].digits = digits;
         rows[n].vol = outVol[k];
         rows[n].openPrice = openPrice;
         rows[n].closePrice = outPrice[k];
         rows[n].mult = mult;
         rows[n].comm = MathAbs(comm) * share;
         rows[n].swapfee = (swap + fee) * share;
         rows[n].openTime = openTime;
         rows[n].closeTime = outTime[k];
         rows[n].openMsc = openMsc;
         rows[n].closeMsc = outMsc[k];
         rows[n].posLastOut = lastOut;
        }
     }
   return ArraySize(rows);
  }

string RowsToCsv(const TradeRow &rows[])
  {
   string csv = "position,symbol,side,quantity,open_time,open_price,close_time,close_price,commission,swap,multiplier,instrument_type\r\n";
   for(int i = 0; i < ArraySize(rows); i++)
      csv += IntegerToString(rows[i].pid) + "," + rows[i].sym + "," + rows[i].side + "," + Num(rows[i].vol, 2) + ","
             + MtTime(rows[i].openTime) + "," + Num(rows[i].openPrice, rows[i].digits + 2) + ","
             + MtTime(rows[i].closeTime) + "," + Num(rows[i].closePrice, rows[i].digits) + ","
             + Num(rows[i].comm, 4) + "," + Num(rows[i].swapfee, 4) + ","
             + Num(rows[i].mult, 8) + "," + rows[i].itype + "\r\n";
   return csv;
  }

bool UploadTrades(SyncState &st, const long login)
  {
   TradeRow rows[];
   datetime from = (st.lastTrade > 0) ? st.lastTrade - 7 * 86400 : TimeCurrent() - (datetime)InpHistoryDays * 86400;
   if(CollectRows(from, st.lastTrade, rows) == 0)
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
        + IntegerToString(login) + ".csv\"\r\nContent-Type: text/csv\r\n\r\n" + RowsToCsv(rows) + "\r\n";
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
               ArraySize(rows), (int)JsonInt(resp, "inserted"), (int)JsonInt(resp, "skipped"));
   datetime maxClose = st.lastTrade;
   for(int i = 0; i < ArraySize(rows); i++)
      if(rows[i].posLastOut > maxClose)
         maxClose = rows[i].posLastOut;
   st.lastTrade = maxClose;

   if(InpSyncExcursion)
      SyncExcursions(st, rows, false);
   return true;
  }

//+------------------------------------------------------------------+
//| Drawdown (MAE) e pico (MFE) de cada trade, pelos ticks do MT5     |
//+------------------------------------------------------------------+
//--- número JSON; ok=false quando ausente ou null
double JsonNumber(const string json, const string key, bool &ok)
  {
   ok = false;
   string pat = "\"" + key + "\"";
   int p = StringFind(json, pat);
   if(p < 0)
      return 0;
   p = StringFind(json, ":", p + StringLen(pat));
   if(p < 0)
      return 0;
   string rest = StringSubstr(json, p + 1, 32);
   StringTrimLeft(rest);
   if(StringLen(rest) == 0 || StringSubstr(rest, 0, 4) == "null" || StringGetCharacter(rest, 0) == '"')
      return 0;
   ok = true;
   return StringToDouble(rest);
  }

//--- "2026-12-01T01:00:00Z" -> datetime (só a parte até os segundos)
datetime IsoToTime(const string iso)
  {
   if(StringLen(iso) < 19)
      return 0;
   string s = StringSubstr(iso, 0, 19);
   StringReplace(s, "-", ".");
   StringReplace(s, "T", " ");
   return StringToTime(s);
  }

//--- extremos do preço entre a entrada e a saída: ticks; se não houver, barras M1
bool PriceExtremes(const TradeRow &r, double &worst, double &best)
  {
   bool isBuy = (r.side == "buy");
   worst = r.openPrice;
   best = r.openPrice;
   bool any = false;

   long span = r.closeMsc - r.openMsc;
   if(span >= 0 && span <= 3 * 86400 * 1000)
     {
      MqlTick ticks[];
      int n = CopyTicksRange(r.sym, ticks, COPY_TICKS_INFO, (ulong)r.openMsc, (ulong)r.closeMsc);
      if(n <= 0)
        {
         Sleep(500); // primeira leitura de um período antigo pode precisar baixar ticks
         n = CopyTicksRange(r.sym, ticks, COPY_TICKS_INFO, (ulong)r.openMsc, (ulong)r.closeMsc);
        }
      for(int i = 0; i < n; i++)
        {
         // compra fecha no bid; venda fecha no ask
         double px = isBuy ? ticks[i].bid : ticks[i].ask;
         if(px <= 0)
            continue;
         any = true;
         if(isBuy)
           {
            worst = MathMin(worst, px);
            best = MathMax(best, px);
           }
         else
           {
            worst = MathMax(worst, px);
            best = MathMin(best, px);
           }
        }
     }

   if(!any)
     {
      MqlRates rates[];
      datetime fromBar = r.openTime - r.openTime % 60;
      int n = CopyRates(r.sym, PERIOD_M1, fromBar, r.closeTime, rates);
      double point = SymbolInfoDouble(r.sym, SYMBOL_POINT);
      for(int i = 0; i < n; i++)
        {
         any = true;
         double spread = rates[i].spread * point; // barras são de bid; venda fecha no ask
         if(isBuy)
           {
            worst = MathMin(worst, rates[i].low);
            best = MathMax(best, rates[i].high);
           }
         else
           {
            worst = MathMax(worst, rates[i].high + spread);
            best = MathMin(best, rates[i].low + spread);
           }
        }
     }

   // a própria saída também é um preço atingido
   if(isBuy)
     {
      worst = MathMin(worst, r.closePrice);
      best = MathMax(best, r.closePrice);
     }
   else
     {
      worst = MathMax(worst, r.closePrice);
      best = MathMin(best, r.closePrice);
     }
   return any;
  }

void Excursion(const TradeRow &r, double &mae, double &mfe)
  {
   double worst, best;
   PriceExtremes(r, worst, best);
   double dir = (r.side == "buy") ? 1.0 : -1.0;
   double adverse = MathMax(0.0, (r.openPrice - worst) * dir);
   double favorable = MathMax(0.0, (best - r.openPrice) * dir);
   mae = NormalizeDouble(adverse * r.vol * r.mult, 2);
   mfe = NormalizeDouble(favorable * r.vol * r.mult, 2);
  }

//--- casa cada linha com o trade do TraderMemos e grava MAE/MFE
//    onlyMissing=true: só trades ainda sem MAE (preenchimento dos antigos)
int SyncExcursions(const SyncState &st, const TradeRow &rows[], const bool onlyMissing)
  {
   if(ArraySize(rows) == 0)
      return 0;
   string resp;
   if(HttpJson("GET", "/api/v1/trades?account_id=" + st.accountId, "", resp) != 200)
      return 0;
   string objs[];
   int n = JsonObjects(resp, objs);
   bool used[];
   ArrayResize(used, ArraySize(rows));
   ArrayInitialize(used, false);

   int sent = 0;
   for(int i = 0; i < n; i++)
     {
      if(JsonString(objs[i], "status") != "closed")
         continue;
      bool okMae, okQ, okE, okX;
      JsonNumber(objs[i], "mae", okMae);
      if(onlyMissing && okMae)
         continue;
      string id = JsonString(objs[i], "id");
      string sym = JsonString(objs[i], "symbol");
      double qty = JsonNumber(objs[i], "qty_opened", okQ);
      double entry = JsonNumber(objs[i], "avg_entry_price", okE);
      double exitPx = JsonNumber(objs[i], "avg_exit_price", okX);
      if(id == "" || !okQ || !okE || !okX)
         continue;
      long dur = (long)(IsoToTime(JsonString(objs[i], "closed_at")) - IsoToTime(JsonString(objs[i], "opened_at")));

      for(int k = 0; k < ArraySize(rows); k++)
        {
         if(used[k] || StringCompare(rows[k].sym, sym, false) != 0)
            continue;
         double tol = MathPow(10, -rows[k].digits);
         if(MathAbs(rows[k].vol - qty) > 1e-6 || MathAbs(rows[k].openPrice - entry) > tol ||
            MathAbs(rows[k].closePrice - exitPx) > tol)
            continue;
         if(MathAbs(dur - (long)(rows[k].closeTime - rows[k].openTime)) > 1)
            continue;
         used[k] = true;
         double mae, mfe;
         Excursion(rows[k], mae, mfe);
         string body = "{\"mae\":" + Num(mae, 2) + ",\"mfe\":" + Num(mfe, 2) + "}";
         uchar data[];
         ToUtf8(body, data);
         string r2;
         // WebRequest só fala GET/POST de forma confiável: PATCH via X-HTTP-Method-Override
         int code = Http("POST", "/api/v1/trades/" + id, "application/json", data, r2, "X-HTTP-Method-Override: PATCH\r\n");
         if(code == 200)
            sent++;
         else
            if(code > 0)
              {
               PrintFormat("TraderMemosSync: drawdown do trade %s recusado (%d): %s", id, code, StringSubstr(r2, 0, 200));
               return sent;
              }
         break;
        }
     }
   if(sent > 0)
      PrintFormat("TraderMemosSync: drawdown (MAE/MFE) gravado em %d trade(s)", sent);
   return sent;
  }

//--- uma vez por conta: calcula o drawdown dos trades já sincronizados
void BackfillExcursions(SyncState &st)
  {
   if(st.excursionDone || !InpSyncExcursion)
      return;
   TradeRow rows[];
   CollectRows(TimeCurrent() - (datetime)InpHistoryDays * 86400, 0, rows);
   SyncExcursions(st, rows, true);
   st.excursionDone = true;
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
      st.excursionDone = false;
     }
   UploadTrades(st, login);
   BackfillExcursions(st);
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
