package
{
   import flash.display.MovieClip;
   import flash.display.Shape;
   import flash.events.Event;
   import flash.events.IOErrorEvent;
   import flash.events.SecurityErrorEvent;
   import flash.events.TimerEvent;
   import flash.filters.GlowFilter;
   import flash.net.URLLoader;
   import flash.net.URLLoaderDataFormat;
   import flash.net.URLRequest;
   import flash.text.AntiAliasType;
   import flash.text.TextField;
   import flash.text.TextFieldAutoSize;
   import flash.text.TextFormat;
   import flash.utils.Timer;
   import flash.utils.getDefinitionByName;
   import flash.utils.getQualifiedClassName;
   import flash.utils.getTimer;

   // PriceScout test build: a HUDModLoader child SWF that listens to the game's vendor
   // data providers from inside HUDMenu and records other players' vending prices.
   //
   // Files it writes through xScal modStorage (Data\modsdata\):
   //   pricescout_history.json  prices seen, per item key (same key as Better Containers)
   //   pricescout_diag.json     what the providers sent, for working out the data shape
   public class PriceScout extends MovieClip
   {
      public static const BUILD:String = "0.11.2";

      private static const HISTORY_STORE:String = "pricescout_history";
      private static const DIAG_STORE:String = "pricescout_diag";
      private static const SETTINGS_STORE:String = "pricescout_settings";
      // Market-price mode prices an item with no market price at its item value plus this
      // percentage, unless pricescout_settings.json says otherwise.
      private static const DEFAULT_NO_MARKET_MARKUP:Number = 30;

      // Better Containers' remembered sale prices: name|level|stars -> price. Its Sale
      // Planner pre-fills a remembered price when you list an item. PriceScout adds its
      // suggestion for items you have not priced, and records what it wrote in FEED_STORE
      // so it only ever updates its own values, never yours.
      private static const BC_STORE:String = "bettercontainers_vendorprices";
      private static const FEED_STORE:String = "pricescout_bcfeed";
      private static const FEED_MIN_VENDORS:int = 2;
      private static const BC_MAX_PRICE:int = 40000;
      private static const BC_REREAD_MS:int = 2000;
      // Recorded in feedWritten for a key whose remembered price market-price mode removed.
      private static const REMOVED:int = -1;

      // Market-price mode hotkey (F10) and Better Containers' Vendor manager key (M), as
      // Windows virtual-key codes for xScal's Input.RegisterKey / IsKeyPressed.
      private static const MODE_KEY:int = 0x79;
      private static const MANAGER_KEY:int = 77;
      // In market-price mode, prices are applied once your machine's stash list arrives,
      // or after this long if it does not.
      private static const MARKET_APPLY_WAIT_MS:int = 2500;

      private static const MAX_LEGENDARY_SAMPLES:int = 5;

      private static const TYPE_PROVIDER:String = "OtherInventoryTypeData";
      private static const INVENTORY_PROVIDER:String = "OtherInventoryData";
      // Items in someone else's camp vending machine (menuType 3) arrive here, not in
      // OtherInventoryData, which is empty for those machines.
      private static const OFFERS_PROVIDER:String = "CampVendingOfferData";
      private static const CONTROL_PROVIDER:String = "PlayerInventoryData";
      // hudMode is "All" in normal play and changes when the Pip-Boy, a container or vendor,
      // the map and so on are open. The status line shows only in the modes listed here.
      private static const HUD_MODE_PROVIDER:String = "HUDModeData";
      private static const STATUS_HUD_MODES:Array = ["All","PowerArmor","ActivateTypeMode","CrosshairAndActivateOnly"];
      // The game publishes the highlighted item here (serverHandleID) when a menu selects it.
      private static const CARD_PROVIDER:String = "InventoryItemCardData";

      private static const MODE_PLAYERVENDING:uint = 1;
      private static const MODE_NPCVENDING:uint = 2;
      private static const MODE_VENDING_MACHINE:uint = 3;
      private static const MACHINE_TYPE_VENDING:uint = 1;

      private static const MAX_PER_ITEM:int = 200;
      private static const MAX_ERRORS:int = 20;
      private static const MAX_LOG:int = 60;
      private static const REWATCH_MIN_MS:int = 1000;
      // Reopening the same vendor sends no new type data or item card, since neither has
      // changed; if none has arrived this long after the menu opens, they are read again.
      private static const REOPEN_CHECK_MS:int = 300;
      private static const CODE_OBJECT_WAIT_FRAMES:int = 1800;
      private static const SAVE_INTERVAL_MS:int = 3000;
      private static const DAY_SECONDS:Number = 86400;
      // Long jobs (saving the history, feeding Better Containers) run a slice per frame,
      // at most this long, so the game never waits on them however big the history is.
      private static const JOB_BUDGET_MS:int = 3;
      // While your own machine waits for the feed (market-price mode, F10) it gets this
      // long a frame instead, to be done before you press M; you are in a menu then.
      private static const VISIT_BUDGET_MS:int = 30;
      // Reading the saved files at login gets this long a frame: nothing can be saved or
      // suggested until they are in.
      private static const LOAD_BUDGET_MS:int = 8;
      // Saved files are read through a window of this many characters (see beginRead).
      private static const READ_WINDOW:int = 2048;
      // The Better Containers feed waits until no menu has been open for this long, so it
      // does not run as a menu closes and the game resumes.
      private static const FEED_QUIET_MS:int = 5000;
      // Steps of the Better Containers feed job.
      private static const FEED_LOAD:int = 0;
      private static const FEED_READ:int = 1;
      private static const FEED_PRICES:int = 2;
      private static const FEED_APPLY:int = 3;
      private static const FEED_ENCODE_BC:int = 4;
      private static const FEED_ENCODE_RECORD:int = 5;

      private static const STATUS_FONT:String = "$MAIN_Font_Bold";
      // Panel text sizes: one for everything, a larger one for the sell price. Styles differ
      // by colour, not size.
      private static const TEXT_SIZE:int = 16;
      private static const PRICE_SIZE:int = 19;
      private static const STATUS_X:Number = 40;
      private static const STATUS_Y:Number = 140;
      private static const STATUS_PAD:Number = 6;

      // Suggestion rules, the same as tools/report.py.
      private static const SUGGEST_DAYS:Number = 30;
      // Characters quote() must escape in JSON: quote, backslash and control characters.
      private static const NEEDS_ESCAPE:RegExp = /["\\\x00-\x1f]/;

      // History older than this is dropped at login.
      private static const HISTORY_KEEP_DAYS:Number = 60;
      private static const PLACEHOLDER_PRICE:Number = 40000;
      // The market price deals are measured against: the lower quartile of vendors'
      // prices. Asking prices lean high, since cheap listings sell and expensive ones stay
      // up. The selling price is set by sellMethod, and is this same quartile by default.
      private static const MARKET_QUANTILE:Number = 0.25;
      // Selling price methods (pricescout_settings.json "sellMethod"):
      //   percentile    the sellPercentile percentile of vendors' prices (default 25)
      //   undercut      the cheapest vendor's price less undercutPercent
      //   fencedMedian  the median, leaving out prices outside Tukey's fences (1.5 IQR)
      private static const METHOD_PERCENTILE:String = "percentile";
      private static const METHOD_UNDERCUT:String = "undercut";
      private static const METHOD_FENCED_MEDIAN:String = "fencedMedian";
      private static const DEFAULT_SELL_PERCENTILE:Number = 25;
      private static const DEFAULT_UNDERCUT_PERCENT:Number = 5;
      // Suggested prices are rounded to this many caps, unless the settings say otherwise.
      private static const DEFAULT_ROUND_TO:int = 5;
      private static const MAX_ROUND_TO:int = 1000;
      private static const TUKEY_K:Number = 1.5;
      // Fewer vendors than this is one person's price, not a market: never fed or used in
      // market-price mode (which sets 0 instead), and shown dimmed.
      private static const MARKET_MIN_VENDORS:int = 2;

      // Price panel: centred under the vendor menu, growing upward from its bottom edge, in
      // HUD coordinates (1920x1080). Better Containers moves the button bar up to just
      // under its lists, leaving the bottom of the screen free; the game's own menu keeps
      // its button bar there, so without Better Containers the panel sits above that bar.
      private static const PANEL_CENTER_X:Number = 960;
      private static const PANEL_BOTTOM_BC:Number = 1066;
      private static const PANEL_BOTTOM_VANILLA:Number = 1018;
      // Better Containers is loaded when its SWF can be read. PriceScout.swf is read too,
      // to tell "not installed" from "files can't be read this way".
      private static const BC_SWF:String = "BetterContainers.swf";
      private static const OWN_SWF:String = "PriceScout.swf";
      private static const PANEL_PAD_X:Number = 14;
      private static const PANEL_PAD_Y:Number = 7;
      private static const PANEL_LINE_GAP:Number = 4;
      private static const PANEL_ALPHA:Number = 0.82;
      private static const ITEM_NAME_LENGTH:int = 40;
      private static const DEAL_NAME_LENGTH:int = 26;

      // Better Containers' palette, so the panel matches the menu above it.
      private static const COLOR_TEXT:uint = 0xFFFFCA;
      private static const COLOR_DIM:uint = 0xDCCB9B;
      private static const COLOR_ACCENT:uint = 0xF5CB5B;
      private static const COLOR_GOOD:uint = 0x55FC42;
      private static const COLOR_BAD:uint = 0xFC4442;
      private static const COLOR_PANEL:uint = 0x080A0D;

      // Best deals: items at least DEAL_MIN_PERCENT below the market price (lower quartile)
      // of DEAL_MIN_VENDORS or more other vendors; the DEALS_SHOWN cheapest relative to market are listed.
      private static const DEAL_MIN_VENDORS:int = 2;
      private static const DEAL_MIN_PERCENT:int = 10;
      private static const DEALS_SHOWN:int = 3;

      // HUDModLoader reads this from the loaded content.
      public var isReloadable:Boolean = false;

      private var topLevel:Object;
      private var dataManager:Object;
      private var codeObj:Object;
      private var waitFrames:int = 0;

      private var history:Object = {};
      private var historyLoaded:Boolean = false;
      private var historySaveBlocked:Boolean = false;
      private var historyDirty:Boolean = false;
      private var diagDirty:Boolean = false;
      private var saveTimer:Timer;

      private var typeData:Object;
      private var inventoryData:Object;
      private var offersData:Object;
      private var playerData:Object;
      private var cardHandle:Number = 0;
      private var cardText:String;
      private var cardData:Object;
      private var feedWritten:Object = {};
      private var feedPending:Boolean = false;
      private var feedStale:Boolean = false;
      private var historyVersion:int = 0;
      private var dealsFor:String;
      private var dealsLine:Array;
      private var bcPrices:Object;
      private var bcPricesAt:int = 0;
      private var bcText:String;
      private var feedOriginals:Object = {};
      private var ownedValues:Object = {};
      private var marketMode:Boolean = false;
      private var keysRegistered:Boolean = false;
      private var modeKeyDown:Boolean = false;
      private var managerKeyDown:Boolean = false;
      private var managerOpenedThisVisit:Boolean = false;
      private var visitApplied:Boolean = false;
      private var appliedAfterManager:Boolean = false;
      private var ownedStashSeen:Boolean = false;
      private var visitStartedAt:int = 0;
      private var lastVendor:String;
      private var rewatching:Boolean = false;
      private var lastRewatch:Object = {};
      private var listOwners:Object = {};
      private var hudMode:String;
      // hudModes seen while a vendor or container was open, this visit and the last one.
      private var visitModes:Object = {};
      private var closedModes:Object = {};
      private var reopenTimer:Timer;
      private var panelBox:Shape;
      // True or false once both probes finish; null while unknown (Better Containers' layout).
      private var betterContainers:Object = null;
      private var probeResults:Object = {};
      private var panelFields:Array = [];
      private var diag:Object;
      private var fullDiagnostics:Boolean = false;
      private var noMarketMarkup:Number = DEFAULT_NO_MARKET_MARKUP;
      private var sellMethod:String = METHOD_PERCENTILE;
      private var sellPercentile:Number = DEFAULT_SELL_PERCENTILE;
      private var undercutPercent:Number = DEFAULT_UNDERCUT_PERCENT;
      // How many vendors' worth of weight the item value (+noMarketMarkup) gets when
      // blended into the selling price; 0 turns blending off.
      private var itemValueWeight:Number = 0;
      private var roundTo:int = DEFAULT_ROUND_TO;
      private var diagMustSave:Boolean = false;
      private var status:TextField;
      private var statusFormat:TextFormat;
      private var statusBox:Shape;

      private var jsonText:String;
      private var jsonPos:int;
      private var jsonBackslash:int = -1;

      // History keys by plain item name, for the legendary and by-name lookups, which
      // would otherwise read every key in the history.
      private var keysByName:Object = {};
      // Each item's encoded "key":[entries] text, kept until its entries change, so a save
      // only encodes the items recorded since the last one.
      private var itemText:Object = {};

      // Jobs run a slice per frame by runJobs: {name, step(deadline):Boolean done, ...}.
      private var jobs:Array = [];
      // The login load: the file being read, the oldest entry kept, and how many were older.
      private var loadReader:Object;
      private var loadCutoff:Number = 0;
      private var loadDropped:int = 0;
      private var historySaving:Boolean = false;
      private var saveKeys:Array;
      private var saveParts:Array;
      private var saveIndex:int = 0;
      // Chunked encoding of flat objects (key -> value) for the jobs: see encodeSlice.
      private var encObjects:Array;
      private var encKeys:Array;
      private var encIndex:int = 0;
      private var encParts:Array;
      private var encDone:Array;
      // The Better Containers feed job, and what it is working on.
      private var feedRunning:Boolean = false;
      // Asked for again while running: run once more when done, with the latest state.
      private var feedAgain:Boolean = false;
      // Your own machine is waiting for this feed (market-price mode or F10).
      private var feedForVisit:Boolean = false;
      private var feedStep:int = 0;
      private var feedMode:Boolean = false;
      private var feedLoaded:String;
      private var feedDoc:Object;
      private var feedReader:Object;
      private var feedKeys:Array;
      private var feedIndex:int = 0;
      private var feedPrices:Object;
      private var feedCounts:Object;
      private var writtenBefore:Object;
      private var originalsBefore:Object;
      private var menuClosedAt:int = 0;
      // Better Containers' file as last parsed or written, kept while its text is unchanged.
      private var bcDoc:Object;
      private var statusLine:String;

      public function PriceScout()
      {
         super();
         this.diag = {
            "build":BUILD,
            "startedAt":nowSeconds(),
            "hudMenu":false,
            "dataManager":"not tried",
            "codeObject":"waiting",
            "historyLoad":"not tried",
            "subscribe":{},
            "events":{},
            "recorded":0,
            "skipped":{},
            "lastType":null,
            "lastInventory":null,
            "lastOffers":null,
            "lastRecorded":[],
            "rewatches":0,
            "betterContainers":"not checked",
            "timings":{},
            "eventLog":[],
            "errors":[]
         };
         addEventListener(Event.ADDED_TO_STAGE,this.onAddedToStage);
      }

      private function onAddedToStage(e:Event) : void
      {
         removeEventListener(Event.ADDED_TO_STAGE,this.onAddedToStage);
         this.createStatus();
         this.probeBetterContainers();
         try
         {
            this.topLevel = stage.getChildAt(0);
            this.diag.hudMenu = this.topLevel != null && getQualifiedClassName(this.topLevel) == "HUDMenu";
         }
         catch(error:Error)
         {
            this.addError("stage.getChildAt(0): " + error.message);
         }
         if(this.diag.hudMenu != true)
         {
            this.setStatus("not loaded into HUDMenu");
            return;
         }
         try
         {
            this.dataManager = getDefinitionByName("Shared.AS3.Data.BSUIDataManager");
            this.diag.dataManager = "ok";
         }
         catch(error:Error)
         {
            this.diag.dataManager = "error: " + error.message;
            this.reportFatal("BSUIDataManager not found: " + error.message);
            return;
         }
         this.reopenTimer = new Timer(REOPEN_CHECK_MS,1);
         this.reopenTimer.addEventListener(TimerEvent.TIMER,this.onReopenCheck);
         this.subscribe(TYPE_PROVIDER);
         this.subscribe(INVENTORY_PROVIDER);
         this.subscribe(OFFERS_PROVIDER);
         this.subscribe(CONTROL_PROVIDER);
         this.subscribe(HUD_MODE_PROVIDER);
         this.subscribe(CARD_PROVIDER);
         this.saveTimer = new Timer(SAVE_INTERVAL_MS);
         this.saveTimer.addEventListener(TimerEvent.TIMER,this.onSaveTimer);
         this.saveTimer.start();
         addEventListener(Event.ENTER_FRAME,this.waitForCodeObject);
         this.updateStatus();
      }

      // ---- Settings ---------------------------------------------------------------------

      // Data\modsdata\pricescout_settings.json, created or completed with the defaults:
      //   "diagnostics": true writes the full diagnostics file (event log, data samples,
      //   legendary item cards, the last vendor's name) instead of a short summary.
      //   "noMarketMarkupPercent": in market-price mode, an item with no market price is
      //   priced at its item value plus this percentage (default 30).
      //   "sellMethod": "percentile" (default), "undercut" or "fencedMedian".
      //   "sellPercentile": the percentile the percentile method uses (default 25).
      //   "undercutPercent": how far below the cheapest vendor undercut goes (default 5).
      //   "itemValueWeight": blends the item value (+noMarketMarkupPercent) into the
      //   selling price as if it were this many vendors (default 0, off).
      //   "roundTo": suggested prices are rounded to the nearest multiple of this many
      //   caps (default 5; "none", 0 or 1 for whole caps). Prices below it are left as they are.
      private function loadSettings() : void
      {
         var stored:* = undefined;
         var parsed:Object = null;
         var complete:Boolean = false;
         var names:Array = ["diagnostics","noMarketMarkupPercent","sellMethod","sellPercentile","undercutPercent","itemValueWeight","roundTo"];
         var name:String = null;
         try
         {
            stored = this.codeObj.modStorage.load(SETTINGS_STORE);
            if(stored !== false)
            {
               parsed = this.parseJson(String(stored)) as Object;
            }
            complete = parsed != null;
            for each(name in names)
            {
               complete = complete && parsed[name] !== undefined;
            }
            if(parsed != null)
            {
               this.fullDiagnostics = parsed.diagnostics == true;
               this.noMarketMarkup = settingNumber(parsed.noMarketMarkupPercent,0,Infinity,this.noMarketMarkup);
               if(parsed.sellMethod == METHOD_PERCENTILE || parsed.sellMethod == METHOD_UNDERCUT || parsed.sellMethod == METHOD_FENCED_MEDIAN)
               {
                  this.sellMethod = String(parsed.sellMethod);
               }
               else if(parsed.sellMethod !== undefined)
               {
                  this.addError("settings: unknown sellMethod \"" + parsed.sellMethod + "\", using " + this.sellMethod);
               }
               this.sellPercentile = settingNumber(parsed.sellPercentile,0,100,this.sellPercentile);
               this.undercutPercent = settingNumber(parsed.undercutPercent,0,100,this.undercutPercent);
               this.itemValueWeight = settingNumber(parsed.itemValueWeight,0,Infinity,this.itemValueWeight);
               // "none" or 0: whole caps, the same as 1.
               if(parsed.roundTo == "none" || (parsed.roundTo !== undefined && parsed.roundTo !== null && parsed.roundTo !== "" && Number(parsed.roundTo) == 0))
               {
                  this.roundTo = 1;
               }
               else
               {
                  this.roundTo = int(Math.floor(settingNumber(parsed.roundTo,1,MAX_ROUND_TO,this.roundTo)));
               }
            }
            // Write the file back with every setting, so missing ones appear with defaults.
            // An unknown sellMethod is kept as typed, so a typo can be seen and fixed.
            if(!complete)
            {
               this.codeObj.modStorage.save(SETTINGS_STORE,"{\"version\":1,\"diagnostics\":" + (this.fullDiagnostics ? "true" : "false") + ",\"noMarketMarkupPercent\":" + this.noMarketMarkup + ",\"sellMethod\":" + quote(parsed != null && parsed.sellMethod !== undefined ? String(parsed.sellMethod) : this.sellMethod) + ",\"sellPercentile\":" + this.sellPercentile + ",\"undercutPercent\":" + this.undercutPercent + ",\"itemValueWeight\":" + this.itemValueWeight + ",\"roundTo\":" + this.roundTo + "}");
            }
         }
         catch(error:Error)
         {
            this.addError("settings: " + error.message);
         }
         this.diag.diagnostics = this.fullDiagnostics ? "full" : "summary (set \"diagnostics\": true in " + SETTINGS_STORE + ".json for full)";
         this.diag.sellMethod = this.methodText() + (this.itemValueWeight > 0 ? ", item value weight " + this.itemValueWeight : "") + ", rounded to " + this.roundTo;
         this.diagMustSave = true;
      }

      // A numeric setting within min..max, or fallback when it is missing or out of range.
      private static function settingNumber(value:*, min:Number, max:Number, fallback:Number) : Number
      {
         if(value === undefined || value === null || isNaN(Number(value)) || Number(value) < min || Number(value) > max)
         {
            return fallback;
         }
         return Number(value);
      }

      private function diagSummary() : Object
      {
         return {
            "build":this.diag.build,
            "diagnostics":this.diag.diagnostics,
            "sellMethod":this.diag.sellMethod,
            "startedAt":this.diag.startedAt,
            "savedAt":this.diag.savedAt,
            "hudMenu":this.diag.hudMenu,
            "dataManager":this.diag.dataManager,
            "codeObject":this.diag.codeObject,
            "historyLoad":this.diag.historyLoad,
            "subscribe":this.diag.subscribe,
            "hotkey":this.diag.hotkey,
            "betterContainers":this.diag.betterContainers,
            "feed":this.diag.feed,
            "timings":this.diag.timings,
            "recorded":this.diag.recorded,
            "errors":this.diag.errors
         };
      }

      // ---- xScal storage ------------------------------------------------------------

      private function waitForCodeObject(e:Event) : void
      {
         var candidate:Object = null;
         try
         {
            candidate = this.topLevel.__SFCodeObj;
            if(candidate != null && candidate.modStorage != null && candidate.modStorage.save is Function)
            {
               this.codeObj = candidate;
            }
         }
         catch(error:Error)
         {
            candidate = null;
         }
         if(this.codeObj != null)
         {
            removeEventListener(Event.ENTER_FRAME,this.waitForCodeObject);
            this.diag.codeObject = "ok after " + this.waitFrames + " frames";
            this.loadSettings();
            this.loadHistory();
            addEventListener(Event.ENTER_FRAME,this.pollKeys);
            this.diagDirty = true;
            this.updateStatus();
            return;
         }
         if(++this.waitFrames >= CODE_OBJECT_WAIT_FRAMES)
         {
            removeEventListener(Event.ENTER_FRAME,this.waitForCodeObject);
            this.diag.codeObject = "timeout: no __SFCodeObj.modStorage after " + this.waitFrames + " frames";
            this.historyLoaded = true;
            this.updateStatus();
         }
      }

      // Reads the history, then the feed record, as jobs, a slice per frame. Until both are
      // in, historyLoaded is false: nothing is saved or fed, and F10 waits.
      private function loadHistory() : void
      {
         var stored:* = undefined;
         var started:int = getTimer();
         this.diag.historyLoad = "loading";
         this.loadCutoff = nowSeconds() - HISTORY_KEEP_DAYS * DAY_SECONDS;
         this.loadDropped = 0;
         try
         {
            stored = this.codeObj.modStorage.load(HISTORY_STORE);
            if(stored === false)
            {
               this.diag.historyLoad = "no file yet";
            }
            else
            {
               this.loadReader = beginRead(String(stored),this.addLoaded);
               this.diag.timings.historyFile = {
                  "chars":this.loadReader.length,
                  "readMs":getTimer() - started
               };
            }
         }
         catch(error:Error)
         {
            this.diag.historyLoad = "error: " + error.message;
            this.historySaveBlocked = true;
         }
         this.addJob("historyLoad",this.historyLoadStep);
      }

      private function historyLoadStep(deadline:int) : Boolean
      {
         try
         {
            if(this.loadReader != null)
            {
               if(!this.readSlice(this.loadReader,deadline))
               {
                  return false;
               }
               if(this.loadReader.doc.items != null)
               {
                  this.diag.historyLoad = "ok, " + this.loadDropped + " entries older than " + HISTORY_KEEP_DAYS + " days dropped";
               }
               else
               {
                  this.diag.historyLoad = "file has no items object";
                  this.historySaveBlocked = true;
               }
            }
         }
         catch(error:Error)
         {
            this.diag.historyLoad = "error: " + error.message;
            this.historySaveBlocked = true;
         }
         this.loadReader = null;
         // A file that exists but cannot be read is never overwritten: saving would replace
         // all its history with this session's prices.
         if(this.historySaveBlocked)
         {
            this.addError(HISTORY_STORE + ".json could not be read, so it will not be saved this session");
         }
         if(this.loadDropped > 0)
         {
            this.historyDirty = true;
         }
         this.historyVersion++;
         this.loadFeedRecord();
         return true;
      }

      // One item from the history file. Entries older than HISTORY_KEEP_DAYS are dropped
      // (suggestions only use SUGGEST_DAYS), and items left with none, so the file stops
      // growing. Prices recorded while the file loads go after the stored ones.
      private function addLoaded(section:String, key:String, value:*) : void
      {
         var stored:Array = value as Array;
         var recorded:Array = null;
         var kept:Array = [];
         var entry:Array = null;
         if(section != "items" || stored == null)
         {
            return;
         }
         for each(entry in stored)
         {
            if(entry != null && Number(entry[0]) >= this.loadCutoff)
            {
               kept.push(entry);
            }
         }
         this.loadDropped += stored.length - kept.length;
         recorded = this.history[key] as Array;
         if(recorded == null)
         {
            if(kept.length > 0)
            {
               this.history[key] = kept;
               this.indexKey(key);
            }
            return;
         }
         for each(entry in recorded)
         {
            if(!hasEntry(kept,entry[3],Number(entry[1]),Number(entry[0])))
            {
               kept.push(entry);
            }
         }
         this.history[key] = kept;
         delete this.itemText[key];
      }

      // Whether list already has this vendor's price on the day of time.
      private static function hasEntry(list:Array, vendor:String, price:Number, time:Number) : Boolean
      {
         var day:Number = Math.floor(time / DAY_SECONDS);
         var old:Array = null;
         for each(old in list)
         {
            if(old[3] == vendor && Number(old[1]) == price && Math.floor(Number(old[0]) / DAY_SECONDS) == day)
            {
               return true;
            }
         }
         return false;
      }

      // ---- Better Containers feed -------------------------------------------------------

      private function loadFeedRecord() : void
      {
         var stored:* = undefined;
         try
         {
            stored = this.codeObj.modStorage.load(FEED_STORE);
            if(stored !== false)
            {
               this.loadReader = beginRead(String(stored));
            }
         }
         catch(error:Error)
         {
            this.addError("feed record: " + error.message);
         }
         this.addJob("feedRecordLoad",this.feedRecordLoadStep);
      }

      private function feedRecordLoadStep(deadline:int) : Boolean
      {
         var parsed:Object = null;
         var key:String = null;
         try
         {
            if(this.loadReader != null)
            {
               if(!this.readSlice(this.loadReader,deadline))
               {
                  return false;
               }
               parsed = this.loadReader.doc;
               if(parsed.written != null)
               {
                  this.feedWritten = parsed.written;
               }
               if(parsed.originals != null)
               {
                  this.feedOriginals = parsed.originals;
               }
               // ownedValues: key -> item value. (Older records kept keys only, as
               // "owned"; those are dropped and rebuilt at your machine.) Items seen at
               // your machine while this loaded are newer than the stored ones.
               if(parsed.ownedValues != null)
               {
                  for(key in this.ownedValues)
                  {
                     parsed.ownedValues[key] = this.ownedValues[key];
                  }
                  this.ownedValues = parsed.ownedValues;
               }
               this.marketMode = parsed.marketMode == true;
            }
         }
         catch(error:Error)
         {
            this.addError("feed record: " + error.message);
         }
         this.loadReader = null;
         this.historyLoaded = true;
         this.feedPending = true;
         this.refreshPanel();
         return true;
      }

      // Market value of an item key, as the panel shows it, or NaN when no vendor had it.
      // Legendary items use every level with the same name and stars.
      private function marketPrice(key:String) : Number
      {
         var stars:int = starsOf(key);
         var entries:Array = stars > 0 ? this.legendaryEntries(key.substr(0,key.indexOf("|")),stars) : this.history[key] as Array;
         var stats:Object = this.suggest(entries,null,this.ownedValue(key));
         return int(stats.count) >= MARKET_MIN_VENDORS ? Number(stats.sell) : NaN;
      }

      // The highlighted item's value, from its list entry or failing that your machine.
      private function panelItemValue(entry:Object, key:String) : Number
      {
         if(entry != null && entry.itemValue != null && Number(entry.itemValue) > 0)
         {
            return Number(entry.itemValue);
         }
         return this.ownedValue(key);
      }

      // The item value of an item seen at your machine, or NaN.
      private function ownedValue(key:String) : Number
      {
         return this.ownedValues[key] !== undefined && this.ownedValues[key] !== null ? Number(this.ownedValues[key]) : NaN;
      }

      // Writes PriceScout's prices into Better Containers' remembered prices, which its
      // Vendor manager reads on the first M press of a machine visit.
      //   Normal mode: adds the market price for non-legendary items seen at
      //   FEED_MIN_VENDORS+ vendors, only where you have no price of your own.
      //   Market-price mode: every remembered price and every item you own is set to the
      //   market price, or 0 when no vendor had it. Your own prices are kept in
      //   feedOriginals and put back when the mode is switched off.
      // It runs as a job, a slice per frame: forVisit when your own machine is waiting
      // for it (market-price mode, F10), which marks the visit applied when it is done.
      private function startFeed(forVisit:Boolean) : void
      {
         if(forVisit)
         {
            this.feedForVisit = true;
         }
         if(this.feedRunning)
         {
            this.feedAgain = true;
            return;
         }
         this.beginFeed();
      }

      private function beginFeed() : void
      {
         this.feedRunning = true;
         this.feedAgain = false;
         // Prices recorded while the job runs mark the feed stale again.
         this.feedStale = false;
         this.feedStep = FEED_LOAD;
         this.feedDoc = null;
         this.feedReader = null;
         this.feedKeys = null;
         this.feedPrices = null;
         this.feedCounts = null;
         this.addJob("feed",this.runFeedStep);
      }

      private function runFeedStep(deadline:int) : Boolean
      {
         var stored:* = undefined;
         var key:String = null;
         var keys:Object = null;
         var parts:Array = null;
         var docText:String = null;
         var first:Object = null;
         var second:Object = null;
         try
         {
            if(this.feedStep == FEED_LOAD)
            {
               stored = this.codeObj.modStorage.load(BC_STORE);
               this.feedLoaded = stored === false ? null : String(stored);
               if(this.feedLoaded == null)
               {
                  this.feedDoc = {"version":1,"prices":{}};
               }
               else if(this.bcDoc != null && this.feedLoaded == this.bcText)
               {
                  this.feedDoc = this.bcDoc;
               }
               else
               {
                  this.feedReader = beginRead(this.feedLoaded);
               }
               this.feedStep = FEED_READ;
            }
            if(this.feedStep == FEED_READ)
            {
               if(this.feedReader != null)
               {
                  if(!this.readSlice(this.feedReader,deadline))
                  {
                     return false;
                  }
                  this.feedDoc = this.feedReader.doc;
                  this.feedReader = null;
                  this.bcDoc = this.feedDoc;
                  this.bcText = this.feedLoaded;
               }
               if(this.feedDoc == null || this.feedDoc.prices == null || this.feedDoc.prices is Array || typeof this.feedDoc.prices != "object")
               {
                  this.diag.feed = "not fed: " + BC_STORE + ".json has no prices object";
                  return this.finishFeed(false);
               }
               this.feedMode = this.marketMode;
               // The keys whose prices the feed needs, worked out a slice at a time below.
               keys = {};
               first = this.feedMode ? this.feedDoc.prices : this.feedWritten;
               second = this.feedMode ? this.ownedValues : this.history;
               for(key in first)
               {
                  keys[key] = true;
               }
               for(key in second)
               {
                  keys[key] = true;
               }
               this.feedKeys = [];
               for(key in keys)
               {
                  this.feedKeys.push(key);
               }
               this.feedIndex = 0;
               this.feedPrices = {};
               this.feedStep = FEED_PRICES;
            }
            if(this.feedStep == FEED_PRICES)
            {
               while(this.feedIndex < this.feedKeys.length)
               {
                  if(getTimer() >= deadline)
                  {
                     return false;
                  }
                  key = this.feedKeys[this.feedIndex++];
                  this.feedPrices[key] = this.feedMode ? this.marketPrice(key) : this.normalFeedPrice(key);
               }
               this.feedStep = FEED_APPLY;
               return false;
            }
            if(this.feedStep == FEED_APPLY)
            {
               // F10 while the prices were worked out: the run that follows applies the
               // new mode, so this one writes nothing.
               if(this.feedMode != this.marketMode)
               {
                  this.feedAgain = true;
                  return this.finishFeed(false);
               }
               // Kept until Better Containers' file is saved, so a run that stops before
               // then does not leave a record of writes that never happened.
               this.writtenBefore = copyOf(this.feedWritten);
               this.originalsBefore = copyOf(this.feedOriginals);
               this.feedCounts = this.feedMode ? this.feedMarketMode(this.feedDoc.prices) : this.feedNormal(this.feedDoc.prices);
               if(int(this.feedCounts.changed) > 0)
               {
                  this.beginEncode([this.feedDoc.prices]);
                  this.feedStep = FEED_ENCODE_BC;
               }
               else
               {
                  this.beginEncode([this.feedWritten,this.feedOriginals,this.ownedValues]);
                  this.feedStep = FEED_ENCODE_RECORD;
               }
               return false;
            }
            if(this.feedStep == FEED_ENCODE_BC)
            {
               if(!this.encodeSlice(deadline))
               {
                  return false;
               }
               parts = [];
               for(key in this.feedDoc)
               {
                  parts.push(quote(key) + ":" + (key == "prices" ? this.encDone[0] : encode(this.feedDoc[key])));
               }
               docText = "{" + parts.join(",") + "}";
               // Better Containers saved while the job ran (you changed a price): its file
               // wins, and the feed runs again from it.
               stored = this.codeObj.modStorage.load(BC_STORE);
               if((stored === false ? null : String(stored)) != this.feedLoaded)
               {
                  this.logEvent("feed restarted: Better Containers saved its prices meanwhile");
                  this.feedAgain = true;
                  this.bcDoc = null;
                  return this.finishFeed(false);
               }
               if(this.codeObj.modStorage.save(BC_STORE,docText) != true)
               {
                  this.addError("modStorage.save(" + BC_STORE + ") returned false");
                  this.bcDoc = null;
                  return this.finishFeed(false);
               }
               this.bcDoc = this.feedDoc;
               this.bcText = docText;
               this.writtenBefore = null;
               this.originalsBefore = null;
               this.beginEncode([this.feedWritten,this.feedOriginals,this.ownedValues]);
               this.feedStep = FEED_ENCODE_RECORD;
               return false;
            }
            if(this.feedStep == FEED_ENCODE_RECORD)
            {
               if(!this.encodeSlice(deadline))
               {
                  return false;
               }
               this.codeObj.modStorage.save(FEED_STORE,"{\"version\":2,\"marketMode\":" + (this.feedMode ? "true" : "false") + ",\"written\":" + this.encDone[0] + ",\"originals\":" + this.encDone[1] + ",\"ownedValues\":" + this.encDone[2] + "}");
               this.bcPrices = this.feedDoc.prices;
               this.bcPricesAt = getTimer();
               this.feedCounts.at = nowSeconds();
               this.feedCounts.mode = this.feedMode ? "market-price" : "normal";
               this.diag.feed = this.feedCounts;
               this.logEvent("fed Better Containers (" + this.feedCounts.mode + "): " + encode(this.feedCounts));
               return this.finishFeed(true);
            }
         }
         catch(error:Error)
         {
            this.addError("feed: " + error.message);
            // The kept parse may hold this run's unsaved changes.
            this.bcDoc = null;
            return this.finishFeed(false);
         }
         return this.finishFeed(false);
      }

      // Ends the feed job (returns true, for runFeedStep), then runs it again if it was
      // asked for meanwhile, or marks your machine's visit applied.
      private function finishFeed(fed:Boolean) : Boolean
      {
         this.feedRunning = false;
         this.feedDoc = null;
         this.feedReader = null;
         this.feedKeys = null;
         this.feedPrices = null;
         this.encObjects = null;
         this.encDone = null;
         if(this.writtenBefore != null)
         {
            this.feedWritten = this.writtenBefore;
            this.feedOriginals = this.originalsBefore;
            this.writtenBefore = null;
            this.originalsBefore = null;
         }
         if(!fed)
         {
            this.feedStale = true;
         }
         if(this.feedAgain)
         {
            this.beginFeed();
            return true;
         }
         if(this.feedForVisit)
         {
            this.feedForVisit = false;
            this.visitApplied = true;
            this.appliedAfterManager = this.managerOpenedThisVisit;
            this.refreshPanel();
         }
         return true;
      }

      // The price worked out for key by this feed run, or worked out now for a key that
      // turned up since (an item first seen at your machine meanwhile).
      private function feedPriceOf(key:String) : Number
      {
         if(this.feedPrices[key] === undefined)
         {
            this.feedPrices[key] = this.feedMode ? this.marketPrice(key) : this.normalFeedPrice(key);
         }
         return Number(this.feedPrices[key]);
      }

      private static function copyOf(source:Object) : Object
      {
         var out:Object = {};
         var key:String = null;
         for(key in source)
         {
            out[key] = source[key];
         }
         return out;
      }

      // Better Containers' file, parsed. Parsing is the slow part, so the last parse (or
      // what the feed last wrote) is reused while the text is unchanged.
      private function readBcDoc(text:String) : Object
      {
         if(this.bcDoc != null && text == this.bcText)
         {
            return this.bcDoc;
         }
         var reader:Object = beginRead(text);
         this.readSlice(reader,int.MAX_VALUE);
         this.bcDoc = reader.doc;
         this.bcText = text;
         return this.bcDoc;
      }

      private function feedNormal(prices:Object) : Object
      {
         var key:String = null;
         var keys:Array = [];
         var price:int = 0;
         var current:* = undefined;
         var counts:Object = {
            "changed":0,
            "added":0,
            "updated":0,
            "yoursKept":0,
            "restored":0,
            "removed":0
         };
         // Undo market-price mode: your prices back, its other values removed, as long as
         // they still hold what PriceScout wrote.
         for(key in this.feedOriginals)
         {
            keys.push(key);
         }
         for each(key in keys)
         {
            if(this.isOurs(key,prices[key]))
            {
               prices[key] = this.feedOriginals[key];
               counts.restored++;
               counts.changed++;
            }
            delete this.feedWritten[key];
         }
         this.feedOriginals = {};
         keys = [];
         for(key in this.feedWritten)
         {
            keys.push(key);
         }
         for each(key in keys)
         {
            if(this.feedPriceOf(key) < 0)
            {
               if(Number(this.feedWritten[key]) != REMOVED && this.isOurs(key,prices[key]))
               {
                  delete prices[key];
                  counts.removed++;
                  counts.changed++;
               }
               delete this.feedWritten[key];
            }
         }
         for(key in this.history)
         {
            price = int(this.feedPriceOf(key));
            if(price < 0)
            {
               continue;
            }
            current = prices[key];
            if(current === undefined || current === null)
            {
               prices[key] = price;
               this.feedWritten[key] = price;
               counts.added++;
               counts.changed++;
            }
            else if(this.feedWritten[key] !== undefined && Number(current) == Number(this.feedWritten[key]))
            {
               if(Number(current) != price)
               {
                  prices[key] = price;
                  counts.updated++;
                  counts.changed++;
               }
               this.feedWritten[key] = price;
            }
            else
            {
               // A price you set in Better Containers: never touched in normal mode.
               delete this.feedWritten[key];
               counts.yoursKept++;
            }
         }
         return counts;
      }

      // The normal feed's price for a key, or -1 when it does not feed that key.
      private function normalFeedPrice(key:String) : int
      {
         var stats:Object = null;
         if(starsOf(key) > 0 || !(this.history[key] is Array))
         {
            return -1;
         }
         stats = this.suggest(this.history[key] as Array,null,this.ownedValue(key));
         if(int(stats.count) < FEED_MIN_VENDORS)
         {
            return -1;
         }
         return int(Math.max(1,Math.min(BC_MAX_PRICE,Math.round(Number(stats.sell)))));
      }

      private function feedMarketMode(prices:Object) : Object
      {
         var keys:Object = {};
         var key:String = null;
         var market:Number = NaN;
         var price:int = 0;
         var current:* = undefined;
         var ours:Boolean = false;
         var counts:Object = {
            "changed":0,
            "atMarket":0,
            "atItemValue":0,
            "removed":0,
            "yoursReplaced":0
         };
         for(key in prices)
         {
            keys[key] = true;
         }
         for(key in this.ownedValues)
         {
            keys[key] = true;
         }
         for(key in keys)
         {
            market = this.feedPriceOf(key);
            // No market price: the item value (known for items seen at your machine), or
            // no remembered price at all (REMOVED), so Better Containers uses the item
            // value itself. Never 0: "Sell checked" would list those items for free.
            if(!isNaN(market))
            {
               price = int(Math.max(1,Math.min(BC_MAX_PRICE,Math.round(market))));
            }
            else if(this.ownedValues[key] !== undefined && Number(this.ownedValues[key]) > 0)
            {
               price = this.noMarketPrice(Number(this.ownedValues[key]));
            }
            else
            {
               price = REMOVED;
            }
            current = prices[key];
            ours = this.isOurs(key,current);
            if(current !== undefined && current !== null && !ours)
            {
               // Your price: kept to put back when the mode is switched off.
               if(this.feedOriginals[key] === undefined)
               {
                  this.feedOriginals[key] = current;
               }
               counts.yoursReplaced++;
            }
            if(price == REMOVED)
            {
               if(current !== undefined && current !== null)
               {
                  delete prices[key];
                  counts.changed++;
               }
               counts.removed++;
            }
            else
            {
               if(current === undefined || current === null || Number(current) != price)
               {
                  prices[key] = price;
                  counts.changed++;
               }
               if(isNaN(market))
               {
                  counts.atItemValue++;
               }
               else
               {
                  counts.atMarket++;
               }
            }
            this.feedWritten[key] = price;
         }
         return counts;
      }

      // Item value plus the no-market markup, rounded to roundTo, at least 1.
      private function noMarketPrice(itemValue:Number) : int
      {
         return int(Math.min(BC_MAX_PRICE,this.roundPrice(itemValue * (1 + this.noMarketMarkup / 100))));
      }

      // A suggested price in whole caps, at least 1: to the nearest multiple of roundTo,
      // except below roundTo, where rounding would make a cheap item free or double it.
      private function roundPrice(price:Number) : Number
      {
         if(price < this.roundTo)
         {
            return Math.max(1,Math.round(price));
         }
         return Math.round(price / this.roundTo) * this.roundTo;
      }

      private function markupText() : String
      {
         return this.noMarketMarkup > 0 ? "item value +" + this.noMarketMarkup + "%" : "item value";
      }

      // True when Better Containers' value for key is what PriceScout last wrote (or
      // removed), so it is PriceScout's to change.
      private function isOurs(key:String, current:*) : Boolean
      {
         if(this.feedWritten[key] === undefined)
         {
            return false;
         }
         if(Number(this.feedWritten[key]) == REMOVED)
         {
            return current === undefined || current === null;
         }
         return current !== undefined && current !== null && Number(current) == Number(this.feedWritten[key]);
      }

      // Every item you have at your own machine (carried and in the machine's stash list),
      // so market-price mode can price items Better Containers has no price for.
      private function captureOwned() : void
      {
         var sources:Array = [this.inventoryData,this.playerData];
         var source:Object = null;
         var entry:Object = null;
         var key:String = null;
         var added:int = 0;
         if(this.typeData == null || this.typeData.ownsVendor != true || uint(this.typeData.menuType) != MODE_VENDING_MACHINE)
         {
            return;
         }
         for each(source in sources)
         {
            if(source == null || !(source.InventoryList is Array))
            {
               continue;
            }
            if(source == this.inventoryData)
            {
               this.ownedStashSeen = true;
            }
            for each(entry in source.InventoryList)
            {
               if(entry == null || entry.isCurrency == true || entry.isQuestItem == true)
               {
                  continue;
               }
               key = itemKey(entry);
               if(this.ownedValues[key] === undefined || Number(this.ownedValues[key]) != Number(entry.itemValue))
               {
                  this.ownedValues[key] = Number(entry.itemValue);
                  added++;
               }
            }
         }
         if(added > 0)
         {
            this.feedStale = true;
            this.visitApplied = false;
            // A feed already running for this visit runs again with these items.
            if(this.feedRunning && this.feedForVisit)
            {
               this.feedAgain = true;
            }
         }
      }

      // At your own machine: F10 switches market-price mode; M (Better Containers'
      // Vendor manager) is watched so the panel can say whether a reopen is needed.
      // In market-price mode the prices are written as soon as your item lists arrive,
      // before the Vendor manager reads them on the first M press.
      private function pollKeys(e:Event) : void
      {
         var atOwn:Boolean = false;
         var modeDown:Boolean = false;
         var managerDown:Boolean = false;
         if(this.codeObj == null)
         {
            return;
         }
         try
         {
            if(!this.keysRegistered)
            {
               this.keysRegistered = this.codeObj.call("Input.RegisterKey",MODE_KEY) == true && this.codeObj.call("Input.RegisterKey",MANAGER_KEY) == true;
               this.diag.hotkey = this.keysRegistered ? "F10 and M registered" : "Input.RegisterKey failed";
               if(!this.keysRegistered)
               {
                  removeEventListener(Event.ENTER_FRAME,this.pollKeys);
                  return;
               }
            }
            atOwn = this.menuOpen() && this.typeData != null && this.typeData.ownsVendor == true && uint(this.typeData.menuType) == MODE_VENDING_MACHINE;
            if(!atOwn)
            {
               this.modeKeyDown = false;
               return;
            }
            modeDown = this.codeObj.call("Input.IsKeyPressed",MODE_KEY) == true;
            managerDown = this.codeObj.call("Input.IsKeyPressed",MANAGER_KEY) == true;
            if(managerDown && !this.managerKeyDown)
            {
               this.managerOpenedThisVisit = true;
            }
            this.managerKeyDown = managerDown;
            // The mode and your own prices are still being read: a feed now would work from
            // an empty record.
            if(!this.historyLoaded)
            {
               this.modeKeyDown = modeDown;
               return;
            }
            if(modeDown && !this.modeKeyDown)
            {
               this.marketMode = !this.marketMode;
               this.logEvent("market-price mode " + (this.marketMode ? "on" : "off"));
               // The feed job marks the visit applied when it is done.
               this.visitApplied = false;
               this.startFeed(true);
               this.refreshPanel();
            }
            this.modeKeyDown = modeDown;
            if(this.marketMode && !this.visitApplied && !this.feedForVisit && (this.ownedStashSeen || getTimer() - this.visitStartedAt > MARKET_APPLY_WAIT_MS))
            {
               this.startFeed(true);
               this.refreshPanel();
            }
         }
         catch(error:Error)
         {
            this.addError("keys: " + error.message);
            removeEventListener(Event.ENTER_FRAME,this.pollKeys);
         }
      }

      private static function starsOf(key:String) : int
      {
         return int(key.substr(key.lastIndexOf("|") + 1));
      }

      private function onSaveTimer(e:TimerEvent) : void
      {
         if(this.codeObj == null)
         {
            return;
         }
         try
         {
            if(this.historyDirty && this.historyLoaded && !this.historySaveBlocked && !this.historySaving)
            {
               this.historyDirty = false;
               this.startHistorySave();
            }
            if(this.feedPending && this.historyLoaded && !this.menuOpen() && getTimer() - this.menuClosedAt >= FEED_QUIET_MS)
            {
               this.feedPending = false;
               this.startFeed(false);
            }
            // Full diagnostics: everything, whenever it changes. Otherwise a short summary
            // with no vendor names, written at login and when an error is added.
            if(this.diagDirty && (this.fullDiagnostics || this.diagMustSave))
            {
               this.diagDirty = false;
               this.diagMustSave = false;
               this.diag.savedAt = nowSeconds();
               if(this.codeObj.modStorage.save(DIAG_STORE,encode(this.fullDiagnostics ? this.diag : this.diagSummary())) != true)
               {
                  this.addError("modStorage.save(" + DIAG_STORE + ") returned false");
               }
            }
         }
         catch(error:Error)
         {
            this.addError("save: " + error.message);
         }
      }

      // ---- Jobs: long work a slice per frame --------------------------------------------

      // step(deadline) works until getTimer() reaches deadline, then returns false, or
      // returns true when the job is done. Its time is kept in diag.timings[name].
      private function addJob(name:String, step:Function) : void
      {
         this.jobs.push({
            "name":name,
            "step":step,
            "startedAt":getTimer(),
            "cpu":0,
            "frames":0,
            "longest":0
         });
         addEventListener(Event.ENTER_FRAME,this.runJobs);
      }

      private function runJobs(e:Event) : void
      {
         var budget:int = JOB_BUDGET_MS;
         var deadline:int = 0;
         var job:Object = null;
         var started:int = 0;
         var spent:int = 0;
         var done:Boolean = false;
         var frameOf:Object = {};
         if(!this.historyLoaded)
         {
            budget = LOAD_BUDGET_MS;
         }
         else if(this.feedForVisit && this.menuOpen())
         {
            budget = VISIT_BUDGET_MS;
         }
         deadline = getTimer() + budget;
         while(this.jobs.length > 0 && getTimer() < deadline)
         {
            job = this.jobs[0];
            started = getTimer();
            try
            {
               done = job.step(deadline) == true;
            }
            catch(error:Error)
            {
               // Steps catch their own errors and clean up; this only keeps a bug in one
               // from running every frame.
               this.addError(job.name + ": " + error.message);
               done = true;
            }
            spent = getTimer() - started;
            job.cpu += spent;
            job.longest = Math.max(job.longest,spent);
            if(frameOf[job.name] == null)
            {
               frameOf[job.name] = true;
               job.frames++;
            }
            if(done)
            {
               this.jobs.shift();
               // The short diag file gets each job's first time this session, and every
               // feed's, which runs only after vendor visits.
               if(this.diag.timings[job.name] == null || job.name == "feed")
               {
                  this.diagMustSave = true;
               }
               this.diag.timings[job.name] = {
                  "cpuMs":job.cpu,
                  "wallMs":getTimer() - job.startedAt,
                  "frames":job.frames,
                  "longestSliceMs":job.longest,
                  "at":nowSeconds()
               };
               this.diagDirty = true;
            }
         }
         if(this.jobs.length == 0)
         {
            removeEventListener(Event.ENTER_FRAME,this.runJobs);
         }
      }

      // Starts encoding objects (flat key -> value maps) for encodeSlice.
      private function beginEncode(objects:Array) : void
      {
         this.encObjects = objects.concat();
         this.encDone = [];
         this.encKeys = null;
      }

      // Encodes the objects given to beginEncode until deadline. True once all are done,
      // their JSON in encDone, in order.
      private function encodeSlice(deadline:int) : Boolean
      {
         var key:String = null;
         var obj:Object = null;
         while(this.encObjects.length > 0)
         {
            obj = this.encObjects[0];
            if(this.encKeys == null)
            {
               this.encKeys = [];
               for(key in obj)
               {
                  this.encKeys.push(key);
               }
               this.encIndex = 0;
               this.encParts = [];
            }
            while(this.encIndex < this.encKeys.length)
            {
               if(getTimer() >= deadline)
               {
                  return false;
               }
               key = this.encKeys[this.encIndex++];
               // Removed since the keys were listed: left out.
               if(obj[key] !== undefined)
               {
                  this.encParts.push(quote(key) + ":" + encode(obj[key]));
               }
            }
            this.encDone.push("{" + this.encParts.join(",") + "}");
            this.encObjects.shift();
            this.encKeys = null;
            this.encParts = null;
         }
         return true;
      }

      // Saves the history as a job. Items recorded while it runs make the history dirty
      // again, so the next save timer picks them up.
      private function startHistorySave() : void
      {
         var key:String = null;
         this.saveKeys = [];
         for(key in this.history)
         {
            this.saveKeys.push(key);
         }
         this.saveParts = [];
         this.saveIndex = 0;
         this.historySaving = true;
         this.addJob("historySave",this.historySaveStep);
      }

      private function historySaveStep(deadline:int) : Boolean
      {
         var key:String = null;
         var list:Array = null;
         var text:* = undefined;
         try
         {
            while(this.saveIndex < this.saveKeys.length)
            {
               if(getTimer() >= deadline)
               {
                  return false;
               }
               key = this.saveKeys[this.saveIndex++];
               list = this.history[key] as Array;
               if(list == null)
               {
                  continue;
               }
               text = this.itemText[key];
               if(text === undefined)
               {
                  text = quote(key) + ":" + encode(list);
                  this.itemText[key] = text;
               }
               this.saveParts.push(text);
            }
            if(this.codeObj.modStorage.save(HISTORY_STORE,"{\"version\":1,\"build\":" + quote(BUILD) + ",\"fields\":[\"time\",\"price\",\"count\",\"vendor\",\"menuType\"],\"items\":{" + this.saveParts.join(",") + "}}") != true)
            {
               this.addError("modStorage.save(" + HISTORY_STORE + ") returned false");
            }
         }
         catch(error:Error)
         {
            this.addError("save: " + error.message);
         }
         this.historySaving = false;
         this.saveKeys = null;
         this.saveParts = null;
         return true;
      }

      // ---- Data providers -----------------------------------------------------------

      private function subscribe(provider:String) : void
      {
         var initial:Object = null;
         this.diag.events[provider] = 0;
         try
         {
            this.dataManager.Subscribe(provider,this.handlerFor(provider));
            this.diag.subscribe[provider] = "ok";
         }
         catch(error:Error)
         {
            this.diag.subscribe[provider] = "error: " + error.message;
            this.addError("Subscribe(" + provider + "): " + error.message);
            return;
         }
         try
         {
            initial = this.dataManager.GetDataFromClient(provider);
            if(initial != null && initial.data != null)
            {
               this.onProvider(provider,initial.data,true);
            }
         }
         catch(error:Error)
         {
            this.addError("GetDataFromClient(" + provider + "): " + error.message);
         }
      }

      private function handlerFor(provider:String) : Function
      {
         var self:PriceScout = this;
         return function(event:*):void
         {
            self.onProvider(provider,event != null ? event.data : null,false);
         };
      }

      public function onProvider(provider:String, data:Object, initial:Boolean) : void
      {
         try
         {
            if(!initial)
            {
               this.diag.events[provider] = int(this.diag.events[provider]) + 1;
            }
            if(provider == TYPE_PROVIDER)
            {
               this.typeData = data;
               this.diag.lastType = dump(data,2);
               this.diag.lastTypeAt = nowSeconds();
               if(data != null && this.menuOpen())
               {
                  this.visitModes[this.hudMode] = true;
               }
               this.onTypeData();
               this.processVendor();
            }
            else if(provider == INVENTORY_PROVIDER)
            {
               this.inventoryData = data;
               this.diag.lastInventory = this.describeInventory(data);
               this.logEvent((initial ? "read " : "event ") + provider + ": " + listSummary(data));
               // At your own machine this list holds its stash; it arrives like the shop
               // list does, as an update without a list that needs reading again.
               if(!initial && (data == null || !(data.InventoryList is Array)) && this.typeData != null && this.typeData.ownsVendor == true)
               {
                  this.rewatch(INVENTORY_PROVIDER,"update without a list");
               }
               this.processVendor();
            }
            else if(provider == OFFERS_PROVIDER)
            {
               this.offersData = data;
               this.diag.lastOffers = this.describeInventory(data);
               this.logEvent((initial ? "read " : "event ") + provider + ": " + listSummary(data));
               // After a vendor opens, the game signals this provider about 2 s later
               // without the list; reading it again then returns the full list.
               if(!initial && (data == null || !(data.InventoryList is Array)))
               {
                  this.rewatch(OFFERS_PROVIDER,"update without a list");
               }
               this.processVendor();
            }
            else if(provider == HUD_MODE_PROVIDER)
            {
               this.onHudMode(data != null ? String(data.hudMode) : null);
               return;
            }
            else if(provider == CONTROL_PROVIDER)
            {
               this.playerData = data;
            }
            else if(provider == CARD_PROVIDER)
            {
               this.cardHandle = data != null ? Number(data.serverHandleID) : 0;
               this.cardText = data != null && data.text != null ? String(data.text) : null;
               this.cardData = data;
               this.diag.lastCard = {
                  "at":nowSeconds(),
                  "serverHandleID":this.cardHandle,
                  "fields":dump(data,0)
               };
            }
            if(provider == TYPE_PROVIDER || provider == INVENTORY_PROVIDER || provider == CONTROL_PROVIDER)
            {
               this.captureOwned();
            }
            this.refreshPanel();
            this.diagDirty = true;
            this.updateStatus();
         }
         catch(error:Error)
         {
            this.addError(provider + " handler: " + error.message);
         }
      }

      // A new vendor (or the same one opened again) gets fresh item lists. The HUD's watch
      // on CampVendingOfferData otherwise keeps the first list it received in the session.
      private function onTypeData() : void
      {
         var vendor:String = this.typeData != null ? this.currentVendor() : null;
         this.logEvent("type menuType=" + (this.typeData != null ? this.typeData.menuType : "-") + " owns=" + (this.typeData != null ? this.typeData.ownsVendor : "-") + " vendor=" + vendor);
         if(vendor == null || vendor == this.lastVendor)
         {
            return;
         }
         this.lastVendor = vendor;
         this.visitStartedAt = getTimer();
         this.rewatch(OFFERS_PROVIDER,"vendor opened");
         this.rewatch(INVENTORY_PROVIDER,"vendor opened");
      }

      // Drops the HUD's watch on a provider and watches it again, then reads the result.
      private function rewatch(provider:String, reason:String) : void
      {
         var now:int = getTimer();
         var fresh:Object = null;
         var data:Object = null;
         if(this.rewatching || this.dataManager == null)
         {
            return;
         }
         if(this.lastRewatch[provider] != null && now - int(this.lastRewatch[provider]) < REWATCH_MIN_MS)
         {
            return;
         }
         this.lastRewatch[provider] = now;
         this.rewatching = true;
         try
         {
            this.dataManager.RemoveWatchFromDataConnector(provider);
            this.dataManager.Subscribe(provider,this.handlerFor(provider));
            fresh = this.dataManager.GetDataFromClient(provider);
            data = fresh != null ? fresh.data : null;
            this.diag.rewatches = int(this.diag.rewatches) + 1;
            this.logEvent("rewatch " + provider + " (" + reason + ")");
            if(data != null)
            {
               this.onProvider(provider,data,true);
            }
         }
         catch(error:Error)
         {
            this.addError("rewatch " + provider + ": " + error.message);
         }
         this.rewatching = false;
      }

      // Menu closed: forget its data so the next menu cannot reuse it.
      private function onMenuClosed() : void
      {
         var mode:String = null;
         for(mode in this.visitModes)
         {
            this.closedModes = this.visitModes;
            break;
         }
         this.visitModes = {};
         this.menuClosedAt = getTimer();
         if(this.feedStale)
         {
            this.feedPending = true;
         }
         // A feed still running for this visit finishes, but no longer marks a visit.
         this.feedForVisit = false;
         this.typeData = null;
         this.offersData = null;
         this.inventoryData = null;
         this.cardHandle = 0;
         this.cardText = null;
         this.lastVendor = null;
         this.managerOpenedThisVisit = false;
         this.managerKeyDown = false;
         this.visitApplied = false;
         this.appliedAfterManager = false;
         this.ownedStashSeen = false;
      }

      private function logEvent(text:String) : void
      {
         var log:Array = this.diag.eventLog as Array;
         var time:Date = null;
         if(!this.fullDiagnostics)
         {
            return;
         }
         time = new Date();
         log.push(pad2(time.hours) + ":" + pad2(time.minutes) + ":" + pad2(time.seconds) + " " + text);
         if(log.length > MAX_LOG)
         {
            log.shift();
         }
         this.diagDirty = true;
      }

      private static function pad2(value:int) : String
      {
         return value < 10 ? "0" + value : String(value);
      }

      private static function listSummary(data:Object) : String
      {
         var list:Array = data != null ? data.InventoryList as Array : null;
         if(list == null)
         {
            return "no list";
         }
         return list.length + " items, fingerprint " + fingerprint(list) + (list.length > 0 ? ", first \"" + String(list[0].text) + "\"" : "");
      }

      // Identifies a list by its items' serverHandleIDs.
      private static function fingerprint(list:Array) : String
      {
         var handles:Array = [];
         var entry:Object = null;
         for each(entry in list)
         {
            handles.push(entry != null ? String(entry.serverHandleID) : "");
         }
         handles.sort();
         return hashText(handles.join(","));
      }

      private function describeInventory(data:Object) : Object
      {
         var list:Array = data != null ? data.InventoryList as Array : null;
         var sample:Array = [];
         var i:int = 0;
         while(list != null && i < list.length && i < 3)
         {
            sample.push(dump(list[i],2));
            i++;
         }
         return {
            "at":nowSeconds(),
            "count":list != null ? list.length : -1,
            "topLevelFields":dump(data,0),
            "sampleItems":sample
         };
      }

      private function processVendor() : void
      {
         var list:Array = null;
         var mode:uint = 0;
         var vendor:String = null;
         var entry:Object = null;
         var price:Number = NaN;
         var recordedNow:int = 0;
         var source:Object = null;
         var print:String = null;
         var owner:String = null;
         if(this.typeData == null)
         {
            return;
         }
         mode = uint(this.typeData.menuType);
         source = mode == MODE_VENDING_MACHINE ? this.offersData : this.inventoryData;
         list = source != null ? source.InventoryList as Array : null;
         if(list == null)
         {
            return;
         }
         // A list already seen at a different vendor is stale data, never this vendor's.
         if(list.length > 0)
         {
            print = fingerprint(list);
            owner = this.typeData.ownsVendor == true ? "own" : this.currentVendor();
            if(this.listOwners[print] != null && this.listOwners[print] != owner)
            {
               this.skip("stale list from another vendor");
               this.logEvent("refused list " + print + ": belongs to " + this.listOwners[print] + ", open vendor is " + owner);
               this.rewatch(source == this.offersData ? OFFERS_PROVIDER : INVENTORY_PROVIDER,"stale list");
               return;
            }
            this.listOwners[print] = owner;
         }
         if(this.typeData.ownsVendor == true)
         {
            this.skip("own vendor or container");
            return;
         }
         if(mode == MODE_NPCVENDING)
         {
            this.skip("npc vendor");
            return;
         }
         vendor = this.currentVendor();
         for each(entry in list)
         {
            price = this.priceOf(entry,mode);
            if(isNaN(price))
            {
               continue;
            }
            if(this.record(itemKey(entry),price,int(entry.count),vendor,mode))
            {
               recordedNow++;
            }
         }
         if(recordedNow == 0 && list.length > 0)
         {
            this.skip("nothing new: no priced items or already recorded today (menuType " + mode + ")");
         }
      }

      // Asking price of an item in another player's vending machine, or NaN.
      private function priceOf(entry:Object, mode:uint) : Number
      {
         var vending:Object = entry != null ? entry.vendingData : null;
         if(vending != null && uint(vending.machineType) == MACHINE_TYPE_VENDING && vending.price != null)
         {
            return Number(vending.price);
         }
         if(mode == MODE_PLAYERVENDING && entry != null && entry.isOffered == true && entry.offerValue != null)
         {
            return Number(entry.offerValue);
         }
         return NaN;
      }

      // One entry per item, vendor, price and day.
      private function record(key:String, price:Number, count:int, vendor:String, mode:uint) : Boolean
      {
         var now:Number = nowSeconds();
         var list:Array = this.history[key] as Array;
         if(list == null)
         {
            list = [];
            this.history[key] = list;
            this.indexKey(key);
         }
         if(hasEntry(list,vendor,price,now))
         {
            return false;
         }
         list.push([now,price,count,vendor,mode]);
         if(list.length > MAX_PER_ITEM)
         {
            list.splice(0,list.length - MAX_PER_ITEM);
         }
         delete this.itemText[key];
         this.diag.recorded = int(this.diag.recorded) + 1;
         (this.diag.lastRecorded as Array).push(key + " = " + price);
         if((this.diag.lastRecorded as Array).length > 10)
         {
            (this.diag.lastRecorded as Array).shift();
         }
         this.historyDirty = true;
         this.feedStale = true;
         this.historyVersion++;
         return true;
      }

      private function skip(reason:String) : void
      {
         this.diag.skipped[reason] = int(this.diag.skipped[reason]) + 1;
      }

      // The open vendor, as stored in the history: a hash of its header (the owner's name).
      private function currentVendor() : String
      {
         return hashText(String(this.typeData.defaultHeaderText) + "|" + String(this.typeData.menuSubType));
      }

      // ---- Suggestions ----------------------------------------------------------------

      // Prices from each vendor's lowest price on the latest day it was seen, over the last
      // SUGGEST_DAYS days. Free listings, placeholder prices and excludeVendor are left out.
      //   sell     the selling price, by sellMethod, blended with itemValue (+markup) when
      //            itemValueWeight is set and itemValue is known
      //   market   the lower quartile, what deals are measured against
      //   median, low, high, count
      private function suggest(entries:Array, excludeVendor:String, itemValue:Number = 0) : Object
      {
         var cutoff:Number = nowSeconds() - SUGGEST_DAYS * DAY_SECONDS;
         var best:Object = {};
         var prices:Array = [];
         var entry:Array = null;
         var vendor:String = null;
         var price:Number = NaN;
         var day:Number = NaN;
         var sell:Number = NaN;
         var blended:Boolean = false;
         for each(entry in entries)
         {
            vendor = String(entry[3]);
            price = Number(entry[1]);
            if(Number(entry[0]) < cutoff || price <= 0 || price >= PLACEHOLDER_PRICE || vendor == excludeVendor)
            {
               continue;
            }
            day = Math.floor(Number(entry[0]) / DAY_SECONDS);
            if(best[vendor] == null || day > best[vendor].day || (day == best[vendor].day && price < best[vendor].price))
            {
               best[vendor] = {"day":day,"price":price};
            }
         }
         for(vendor in best)
         {
            prices.push(best[vendor].price);
         }
         if(prices.length == 0)
         {
            return {"count":0};
         }
         prices.sort(Array.NUMERIC);
         sell = this.methodPrice(prices);
         if(this.itemValueWeight > 0 && itemValue > 0)
         {
            // Shrinks thin markets toward the item value: with 2 vendors and a weight of 3
            // the item value counts for 60%, with 30 vendors for 9%.
            sell = (prices.length * sell + this.itemValueWeight * itemValue * (1 + this.noMarketMarkup / 100)) / (prices.length + this.itemValueWeight);
            blended = true;
         }
         return {
            "count":prices.length,
            "sell":this.roundPrice(sell),
            "blended":blended,
            "market":Math.round(quantile(prices,MARKET_QUANTILE)),
            "median":Math.round(quantile(prices,0.5)),
            "low":prices[0],
            "high":prices[prices.length - 1]
         };
      }

      // The selling price of sorted vendor prices by sellMethod, before blending.
      private function methodPrice(sorted:Array) : Number
      {
         var q1:Number = NaN;
         var q3:Number = NaN;
         var fence:Number = NaN;
         var kept:Array = null;
         var price:Number = NaN;
         if(this.sellMethod == METHOD_UNDERCUT)
         {
            return Number(sorted[0]) * (1 - this.undercutPercent / 100);
         }
         if(this.sellMethod == METHOD_FENCED_MEDIAN)
         {
            // Tukey's fences: prices more than 1.5 interquartile ranges outside the middle
            // half are left out. With 3 vendors or fewer, nothing is ever outside them.
            q1 = quantile(sorted,0.25);
            q3 = quantile(sorted,0.75);
            fence = TUKEY_K * (q3 - q1);
            kept = [];
            for each(price in sorted)
            {
               if(price >= q1 - fence && price <= q3 + fence)
               {
                  kept.push(price);
               }
            }
            return quantile(kept,0.5);
         }
         return quantile(sorted,this.sellPercentile / 100);
      }

      // The active selling method, for the panel and diagnostics.
      private function methodText() : String
      {
         if(this.sellMethod == METHOD_UNDERCUT)
         {
            return "cheapest -" + this.undercutPercent + "%";
         }
         if(this.sellMethod == METHOD_FENCED_MEDIAN)
         {
            return "fenced median";
         }
         return "percentile " + this.sellPercentile;
      }

      // True when the panel should name the method: anything but the default lower quartile.
      private function methodIsCustom() : Boolean
      {
         return this.sellMethod != METHOD_PERCENTILE || this.sellPercentile != DEFAULT_SELL_PERCENTILE;
      }

      // The list entry with this serverHandleID, or failing that this name, in the lists
      // the mod has for the open menu.
      private function findEntry(handle:Number, name:String) : Object
      {
         var sources:Array = [this.offersData,this.inventoryData,this.playerData];
         var source:Object = null;
         var entry:Object = null;
         var byName:Object = null;
         var wanted:String = name != null ? plainName(name) : null;
         for each(source in sources)
         {
            if(source == null || !(source.InventoryList is Array))
            {
               continue;
            }
            for each(entry in source.InventoryList)
            {
               if(entry == null)
               {
                  continue;
               }
               if(Number(entry.serverHandleID) == handle)
               {
                  return entry;
               }
               if(byName == null && wanted != null && plainName(String(entry.text)) == wanted)
               {
                  byName = entry;
               }
            }
         }
         return byName;
      }

      // History entries for a legendary item: same name and star count, any level.
      private function legendaryEntries(name:String, stars:int) : Array
      {
         var out:Array = [];
         var key:String = null;
         var keys:Array = this.keysByName[plainName(name)] as Array;
         for each(key in keys)
         {
            if(starsOf(key) == stars && this.history[key] is Array)
            {
               out = out.concat(this.history[key]);
            }
         }
         return out;
      }

      private function indexKey(key:String) : void
      {
         var name:String = plainName(key.substr(0,key.indexOf("|")));
         var keys:Array = this.keysByName[name] as Array;
         if(keys == null)
         {
            keys = [];
            this.keysByName[name] = keys;
         }
         keys.push(key);
      }

      // Saves the highlighted legendary item's list entry and item card to the diag file
      // (up to MAX_LEGENDARY_SAMPLES items), to see how effects are reported.
      private function captureLegendaryCard(entry:Object) : void
      {
         var samples:Array = this.diag.legendaryCards as Array;
         var sample:Object = null;
         if(!this.fullDiagnostics)
         {
            return;
         }
         var rows:Array = [];
         var row:Object = null;
         if(samples == null)
         {
            samples = [];
            this.diag.legendaryCards = samples;
         }
         for each(sample in samples)
         {
            if(sample.serverHandleID == this.cardHandle)
            {
               return;
            }
         }
         if(samples.length >= MAX_LEGENDARY_SAMPLES || this.cardData == null || Number(this.cardData.serverHandleID) != this.cardHandle)
         {
            return;
         }
         for each(row in this.cardData.itemCardEntries)
         {
            rows.push(dump(row,1));
         }
         samples.push({
            "serverHandleID":this.cardHandle,
            "listEntry":dump(entry,1),
            "cardText":dump(this.cardData.text,0),
            "cardEntries":rows
         });
         this.logEvent("captured legendary card: " + String(entry.text));
      }

      // Every history entry whose item name matches, across levels and star counts.
      private function entriesByName(name:String) : Array
      {
         var out:Array = [];
         var key:String = null;
         var keys:Array = this.keysByName[plainName(name)] as Array;
         for each(key in keys)
         {
            if(this.history[key] is Array)
            {
               out = out.concat(this.history[key]);
            }
         }
         return out;
      }

      // Lower case, without the leading space and sort-tag glyph (U+00B6) some item
      // sorting setups put in front of names.
      private static function plainName(text:String) : String
      {
         var out:String = text.toLowerCase();
         while(out.length > 0 && (out.charAt(0) == " " || out.charCodeAt(0) == 182))
         {
            out = out.substr(1);
         }
         return out;
      }

      private function menuOpen() : Boolean
      {
         return this.hudMode != null && STATUS_HUD_MODES.indexOf(this.hudMode) < 0;
      }

      // Item name without the sort-tag glyph and [TAG] prefix, at most maxLength characters.
      private static function shortName(text:String, maxLength:int) : String
      {
         var name:String = text;
         while(name.length > 0 && (name.charAt(0) == " " || name.charCodeAt(0) == 182 || name.charCodeAt(0) == 177))
         {
            name = name.substr(1);
         }
         if(name.charAt(0) == "[" && name.indexOf("] ") > 0)
         {
            name = name.substr(name.indexOf("] ") + 2);
         }
         return name.length > maxLength ? name.substr(0,maxLength - 1) + "..." : name;
      }

      // Better Containers' remembered prices, re-read every BC_REREAD_MS at your own machine.
      private function loadBcPrices() : void
      {
         var stored:* = undefined;
         var doc:Object = null;
         if(this.codeObj == null)
         {
            return;
         }
         try
         {
            stored = this.codeObj.modStorage.load(BC_STORE);
            if(stored === false)
            {
               this.bcPrices = {};
               this.bcDoc = null;
               this.bcText = null;
               return;
            }
            doc = this.readBcDoc(String(stored));
            this.bcPrices = doc != null && doc.prices != null ? doc.prices : null;
         }
         catch(error:Error)
         {
            this.addError("read " + BC_STORE + ": " + error.message);
         }
      }

      // Linear-interpolated quantile (0..1) of sorted numbers.
      private static function quantile(sorted:Array, q:Number) : Number
      {
         var pos:Number = q * (sorted.length - 1);
         var below:int = int(Math.floor(pos));
         var above:int = int(Math.min(sorted.length - 1,below + 1));
         return Number(sorted[below]) + (Number(sorted[above]) - Number(sorted[below])) * (pos - below);
      }

      private static function percentDiff(value:Number, reference:Number) : String
      {
         var pct:Number = Math.round((value - reference) / reference * 100);
         if(pct == 0)
         {
            return "at market";
         }
         return (pct > 0 ? "+" : "") + pct + "%";
      }

      // Same key Better Containers uses for its remembered sale prices.
      private static function itemKey(entry:Object) : String
      {
         return String(entry.text).toLowerCase() + "|" + int(entry.itemLevel) + "|" + (entry.isLegendary == true ? int(entry.numLegendaryStars) : 0);
      }

      // ---- Price panel ------------------------------------------------------------------
      //
      // Lines of styled pieces ({t:text, s:style}) laid out left to right, below the vendor
      // menu's button bar. Styles follow Better Containers' palette.

      private static function piece(text:String, style:String) : Object
      {
         return {"t":text,"s":style};
      }

      // Green when the price is good for you, red when it is not. buying: lower is good.
      private static function percentPiece(value:Number, reference:Number, buying:Boolean) : Object
      {
         var style:String = "dim";
         if(value < reference)
         {
            style = buying ? "good" : "bad";
         }
         else if(value > reference)
         {
            style = buying ? "bad" : "good";
         }
         return piece(percentDiff(value,reference),style);
      }

      private static function linesText(lines:Array) : String
      {
         var out:Array = [];
         var line:Array = null;
         var parts:Array = null;
         var p:Object = null;
         for each(line in lines)
         {
            parts = [];
            for each(p in line)
            {
               parts.push(p.t);
            }
            out.push(parts.join(" "));
         }
         return out.join("\n");
      }

      // While a vending machine is open: the highlighted item, and either the best deals
      // (another player's shop) or market-price mode (your own machine).
      private function refreshPanel() : void
      {
         var lines:Array = [];
         var item:Array = null;
         var list:Array = null;
         if(this.panelBox == null)
         {
            return;
         }
         if(!this.menuOpen() || this.typeData == null || uint(this.typeData.menuType) != MODE_VENDING_MACHINE)
         {
            this.showPanel(null);
            return;
         }
         // Prices worked out from part of the history would be wrong.
         if(this.codeObj != null && !this.historyLoaded)
         {
            this.showPanel([[piece("PRICESCOUT","label"),piece("loading your price history...","dim")]]);
            return;
         }
         if(this.cardHandle != 0)
         {
            item = this.highlightedPieces();
            if(item != null)
            {
               lines.push(item);
            }
         }
         list = this.offersData != null ? this.offersData.InventoryList as Array : null;
         if(this.typeData.ownsVendor != true && list != null && list.length > 0)
         {
            lines.push(this.dealsPieces(list));
         }
         if(this.typeData.ownsVendor == true)
         {
            lines.push(this.modePieces());
         }
         this.showPanel(lines.length > 0 ? lines : null);
      }

      // Best deals in the open shop: its non-legendary items compared with the selling price of
      // at least DEAL_MIN_VENDORS other vendors, cheapest stack per item. Cached per list.
      private function dealsPieces(list:Array) : Array
      {
         var print:String = fingerprint(list) + "|" + this.historyVersion;
         var vendor:String = null;
         var cheapest:Object = {};
         var entry:Object = null;
         var key:String = null;
         var here:Number = NaN;
         var stats:Object = null;
         var deals:Array = [];
         var compared:int = 0;
         var line:Array = [piece("BEST DEALS","label")];
         var deal:Object = null;
         var known:Object = {};
         var knownCount:int = 0;
         if(print == this.dealsFor)
         {
            return this.dealsLine;
         }
         vendor = this.currentVendor();
         // Only a list accepted as this shop's (see processVendor), never a stale one.
         if(this.listOwners[fingerprint(list)] != vendor)
         {
            line.push(piece("waiting for this shop's item list","dim"));
            return line;
         }
         for each(entry in list)
         {
            if(entry == null || entry.isLegendary == true)
            {
               continue;
            }
            here = this.priceOf(entry,MODE_VENDING_MACHINE);
            if(isNaN(here))
            {
               continue;
            }
            key = itemKey(entry);
            // Plans and recipes you already know (the game flags them per viewer).
            if(entry.isLearnedRecipe == true)
            {
               known[key] = true;
               continue;
            }
            if(cheapest[key] == null || here < cheapest[key].here)
            {
               cheapest[key] = {"entry":entry,"here":here};
            }
         }
         for(key in cheapest)
         {
            stats = this.suggest(this.history[key] as Array,vendor);
            // Measured against the lower quartile whatever the selling method, so an
            // undercut seller still sees the same deals.
            if(int(stats.count) < DEAL_MIN_VENDORS || Number(stats.market) <= 0)
            {
               continue;
            }
            compared++;
            here = cheapest[key].here;
            if((here - stats.market) / stats.market * 100 <= -DEAL_MIN_PERCENT)
            {
               deals.push({
                  "name":shortName(String(cheapest[key].entry.text),DEAL_NAME_LENGTH),
                  "here":here,
                  "market":stats.market,
                  "ratio":here / stats.market
               });
            }
         }
         deals.sortOn("ratio",Array.NUMERIC);
         for(key in known)
         {
            knownCount++;
         }
         if(compared == 0)
         {
            line.push(piece("nothing here seen at " + DEAL_MIN_VENDORS + "+ other vendors yet","dim"));
         }
         else if(deals.length == 0)
         {
            line.push(piece("none " + DEAL_MIN_PERCENT + "%+ below market  (" + compared + " compared)","dim"));
         }
         else
         {
            line.push(piece(deals.length + " of " + compared + " compared","dim"));
            for each(deal in deals.slice(0,DEALS_SHOWN))
            {
               line.push(piece(deal.name,"gap"));
               line.push(piece(String(deal.here),"value"));
               line.push(percentPiece(deal.here,deal.market,true));
            }
         }
         if(knownCount > 0)
         {
            line.push(piece(knownCount + " known plans hidden","dimgap"));
         }
         this.dealsFor = print;
         this.dealsLine = line;
         this.diag.deals = linesText([line]);
         return line;
      }

      // The highlighted item: name, market price, vendors and range, and either this
      // shop's price or where your Better Containers price comes from. Null when the item
      // cannot be identified.
      private function highlightedPieces() : Array
      {
         var entry:Object = null;
         var key:String = null;
         var browsingOther:Boolean = false;
         var stats:Object = null;
         var here:Number = NaN;
         var legendary:Boolean = false;
         var exact:Boolean = false;
         var line:Array = [piece("PRICESCOUT","label")];
         entry = this.findEntry(this.cardHandle,this.cardText);
         if(entry == null)
         {
            // The lists may be stale; fetch them again and retry once.
            this.rewatch(OFFERS_PROVIDER,"highlighted item not in lists");
            this.rewatch(INVENTORY_PROVIDER,"highlighted item not in lists");
            entry = this.findEntry(this.cardHandle,this.cardText);
         }
         browsingOther = this.typeData.ownsVendor != true;
         exact = entry != null && Number(entry.serverHandleID) == this.cardHandle;
         if(entry != null && entry.isLegendary == true)
         {
            // Vendor lists show a legendary item's name (base item and 1st-star effect),
            // stars and level, never its other effects, so this is the closest match:
            // same name and stars, any level.
            legendary = true;
            key = itemKey(entry);
            stats = this.suggest(this.legendaryEntries(String(entry.text),int(entry.numLegendaryStars)),browsingOther ? this.currentVendor() : null,this.panelItemValue(entry,key));
            if(exact)
            {
               this.captureLegendaryCard(entry);
            }
         }
         else if(entry != null)
         {
            key = itemKey(entry);
            stats = this.suggest(this.history[key] as Array,browsingOther ? this.currentVendor() : null,this.panelItemValue(entry,key));
         }
         else if(this.cardText != null)
         {
            // Not in any list: match history by name, across levels and star counts.
            key = "name:" + plainName(this.cardText);
            stats = this.suggest(this.entriesByName(this.cardText),browsingOther ? this.currentVendor() : null);
         }
         else
         {
            this.diag.selection = "serverHandleID " + this.cardHandle + " not in any list, and no name";
            return null;
         }
         // Named, because Better Containers' Vendor manager has its own highlight that the
         // game never sees, so this line follows the window underneath instead.
         line.push(piece(shortName(entry != null ? String(entry.text) : this.cardText,ITEM_NAME_LENGTH),"name"));
         if(int(stats.count) == 0)
         {
            line.push(piece(browsingOther ? "no other vendors seen with this item yet" : "no prices seen yet","dimgap"));
         }
         else if(int(stats.count) < MARKET_MIN_VENDORS)
         {
            // One vendor's asking price is not a market: shown, but dimmed and unused.
            line.push(piece("1 vendor only","dimgap"));
            line.push(piece(String(stats.low),"dim"));
         }
         else
         {
            // Sell: by sellMethod, the lower quartile of vendors' prices by default,
            // competitive without matching the cheapest. Typical: the median asking price.
            line.push(piece("sell","dimgap"));
            line.push(piece(String(stats.sell),"price"));
            if(this.methodIsCustom() || stats.blended == true)
            {
               line.push(piece((this.methodIsCustom() ? this.methodText() : "") + (this.methodIsCustom() && stats.blended == true ? ", " : "") + (stats.blended == true ? "with item value" : ""),"dim"));
            }
            line.push(piece("typical " + stats.median,"dim"));
            line.push(piece(stats.count + " vendors   " + stats.low + "-" + stats.high,"dimgap"));
            if(legendary)
            {
               line.push(piece("same name & stars, other effects not compared","dim"));
            }
         }
         // Only an exact serverHandleID match is this vendor's listing.
         if(browsingOther && exact && int(stats.count) >= MARKET_MIN_VENDORS)
         {
            here = this.priceOf(entry,MODE_VENDING_MACHINE);
            if(!isNaN(here) && stats.sell > 0)
            {
               line.push(piece("here","dimgap"));
               line.push(piece(String(here),"value"));
               line.push(percentPiece(here,stats.sell,true));
            }
         }
         // At your own machine: where the price Better Containers will use comes from.
         if(!browsingOther && exact)
         {
            line = line.concat(this.ownPricePieces(entry,key,stats));
         }
         this.diag.selection = key + " -> " + linesText([line]);
         return line;
      }

      // For an item at your own machine: its listed price, or the price Better Containers
      // remembers for it and whether PriceScout or you set it.
      private function ownPricePieces(entry:Object, key:String, stats:Object) : Array
      {
         var listed:Number = this.priceOf(entry,MODE_VENDING_MACHINE);
         var saved:* = undefined;
         var hasMarket:Boolean = stats != null && int(stats.count) >= MARKET_MIN_VENDORS && Number(stats.sell) > 0;
         var out:Array = [];
         if(!isNaN(listed))
         {
            out.push(piece("listed at","dimgap"));
            out.push(piece(String(listed),"value"));
            if(hasMarket)
            {
               out.push(percentPiece(listed,stats.sell,false));
            }
            return out;
         }
         // Better Containers saves when you change a price, so re-read now and then.
         if(this.bcPrices == null || getTimer() - this.bcPricesAt > BC_REREAD_MS)
         {
            this.bcPricesAt = getTimer();
            this.loadBcPrices();
         }
         if(this.bcPrices == null)
         {
            return out;
         }
         saved = this.bcPrices[key];
         if(saved === undefined || saved === null)
         {
            out.push(piece("BC price: item value","dimgap"));
            return out;
         }
         if(this.feedWritten[key] !== undefined && Number(saved) == Number(this.feedWritten[key]))
         {
            out.push(piece("BC price","dimgap"));
            out.push(piece(String(saved),"value"));
            out.push(piece(hasMarket ? "from PriceScout" : this.markupText() + ", no market data","dim"));
            return out;
         }
         out.push(piece("your BC price","dimgap"));
         out.push(piece(String(saved),"value"));
         if(hasMarket)
         {
            out.push(percentPiece(Number(saved),stats.sell,false));
         }
         return out;
      }

      // At your own machine: market-price mode and its F10 switch.
      private function modePieces() : Array
      {
         var line:Array = [piece("MARKET MODE","label")];
         if(this.marketMode)
         {
            line.push(piece(this.visitApplied ? "ON" : "applying...","good"));
            line.push(piece("every BC price = market, " + this.markupText() + " when no data","dimgap"));
            line.push(piece("F10 to turn off","dimgap"));
         }
         else
         {
            line.push(piece("OFF","dim"));
            if(this.visitApplied)
            {
               line.push(piece("your prices are back","dimgap"));
            }
            else if(this.feedForVisit)
            {
               line.push(piece("putting your prices back...","dimgap"));
            }
            else
            {
               line.push(piece("F10 sets every BC price to market (" + this.markupText() + " when no data)","dimgap"));
            }
         }
         if(this.appliedAfterManager)
         {
            line.push(piece("reopen this machine to load it into the Vendor manager","badgap"));
         }
         return line;
      }

      private function formatFor(style:String) : TextFormat
      {
         switch(style)
         {
            case "label":
               return new TextFormat(STATUS_FONT,TEXT_SIZE,COLOR_ACCENT,true);
            case "name":
               return new TextFormat(STATUS_FONT,TEXT_SIZE,COLOR_TEXT,true);
            case "price":
               return new TextFormat(STATUS_FONT,PRICE_SIZE,COLOR_ACCENT,true);
            case "value":
               return new TextFormat(STATUS_FONT,TEXT_SIZE,COLOR_TEXT,true);
            case "good":
               return new TextFormat(STATUS_FONT,TEXT_SIZE,COLOR_GOOD,true);
            case "bad":
            case "badgap":
               return new TextFormat(STATUS_FONT,TEXT_SIZE,COLOR_BAD,true);
            case "gap":
               return new TextFormat(STATUS_FONT,TEXT_SIZE,COLOR_TEXT,true);
            default:
               return new TextFormat(STATUS_FONT,TEXT_SIZE,COLOR_DIM,true);
         }
      }

      // Space before a piece: wider before a new group ("gap" styles), small otherwise.
      private static function spaceBefore(style:String) : Number
      {
         return style == "gap" || style == "dimgap" || style == "badgap" || style == "name" ? 22 : 8;
      }

      // lines: Array of piece arrays, or null to hide the panel.
      private function showPanel(lines:Array) : void
      {
         var used:int = 0;
         var line:Array = null;
         var p:Object = null;
         var field:TextField = null;
         var rows:Array = [];
         var pieces:Array = null;
         var row:Object = null;
         var cx:Number = 0;
         var lineHeight:Number = 0;
         var panelWidth:Number = 0;
         var panelHeight:Number = 0;
         var left:Number = NaN;
         var top:Number = NaN;
         var cy:Number = 0;
         var i:int = 0;
         if(lines == null)
         {
            for each(field in this.panelFields)
            {
               field.visible = false;
            }
            this.panelBox.visible = false;
            return;
         }
         try
         {
            // Measure: each piece's field placed at cx within its row.
            for each(line in lines)
            {
               pieces = [];
               cx = 0;
               lineHeight = 0;
               i = 0;
               for each(p in line)
               {
                  if(used >= this.panelFields.length)
                  {
                     field = this.makeText();
                     addChild(field);
                     this.panelFields.push(field);
                  }
                  field = this.panelFields[used++];
                  field.text = String(p.t);
                  field.setTextFormat(this.formatFor(String(p.s)));
                  if(i > 0)
                  {
                     cx += spaceBefore(String(p.s));
                  }
                  pieces.push({"field":field,"offset":cx});
                  cx += field.textWidth + 4;
                  lineHeight = Math.max(lineHeight,field.textHeight + 4);
                  i++;
               }
               rows.push({"pieces":pieces,"lineHeight":lineHeight});
               panelWidth = Math.max(panelWidth,cx);
               panelHeight += lineHeight + (rows.length > 1 ? PANEL_LINE_GAP : 0);
            }
            for(i = used; i < this.panelFields.length; i++)
            {
               this.panelFields[i].visible = false;
            }
            left = PANEL_CENTER_X - (panelWidth + PANEL_PAD_X * 2) / 2;
            top = (this.betterContainers === false ? PANEL_BOTTOM_VANILLA : PANEL_BOTTOM_BC) - (panelHeight + PANEL_PAD_Y * 2);
            this.panelBox.graphics.clear();
            this.panelBox.graphics.beginFill(COLOR_PANEL,PANEL_ALPHA);
            this.panelBox.graphics.drawRect(left,top,panelWidth + PANEL_PAD_X * 2,panelHeight + PANEL_PAD_Y * 2);
            this.panelBox.graphics.endFill();
            this.panelBox.graphics.beginFill(COLOR_ACCENT,0.6);
            this.panelBox.graphics.drawRect(left,top,panelWidth + PANEL_PAD_X * 2,2);
            this.panelBox.graphics.endFill();
            this.panelBox.visible = true;
            // Place: pieces share a bottom edge within their row.
            cy = top + PANEL_PAD_Y;
            for each(row in rows)
            {
               for each(p in row.pieces)
               {
                  field = p.field;
                  field.x = left + PANEL_PAD_X + p.offset;
                  field.y = cy + row.lineHeight - (field.textHeight + 4);
                  field.visible = true;
               }
               cy += row.lineHeight + PANEL_LINE_GAP;
            }
         }
         catch(error:Error)
         {
            this.addError("price panel: " + error.message);
         }
      }

      // ---- Better Containers check ------------------------------------------------

      // Reads Better Containers' SWF and PriceScout's own, so the panel can sit where each
      // vendor menu leaves room. Nothing is run; only whether each file can be read matters.
      private function probeBetterContainers() : void
      {
         this.diag.betterContainers = "checking";
         this.probe(OWN_SWF);
         this.probe(BC_SWF);
      }

      private function probe(path:String) : void
      {
         var loader:URLLoader = new URLLoader();
         var self:PriceScout = this;
         var done:Function = function(found:Boolean, detail:String):void
         {
            loader.removeEventListener(Event.COMPLETE,onComplete);
            loader.removeEventListener(IOErrorEvent.IO_ERROR,onError);
            loader.removeEventListener(SecurityErrorEvent.SECURITY_ERROR,onError);
            self.probeDone(path,found,detail);
         };
         var onComplete:Function = function(e:Event):void
         {
            done(true,"read");
         };
         var onError:Function = function(e:Event):void
         {
            done(false,e.type);
         };
         loader.dataFormat = URLLoaderDataFormat.BINARY;
         loader.addEventListener(Event.COMPLETE,onComplete);
         loader.addEventListener(IOErrorEvent.IO_ERROR,onError);
         loader.addEventListener(SecurityErrorEvent.SECURITY_ERROR,onError);
         try
         {
            loader.load(new URLRequest(path));
         }
         catch(error:Error)
         {
            done(false,"error: " + error.message);
         }
      }

      private function probeDone(path:String, found:Boolean, detail:String) : void
      {
         this.probeResults[path] = {"found":found,"detail":detail};
         if(this.probeResults[OWN_SWF] == null || this.probeResults[BC_SWF] == null)
         {
            return;
         }
         if(this.probeResults[OWN_SWF].found != true)
         {
            // Can't read files this way, so Better Containers' layout stays.
            this.betterContainers = null;
            this.diag.betterContainers = "unknown: " + OWN_SWF + " " + this.probeResults[OWN_SWF].detail;
         }
         else
         {
            this.betterContainers = this.probeResults[BC_SWF].found == true;
            this.diag.betterContainers = this.betterContainers ? "loaded" : "not loaded (" + this.probeResults[BC_SWF].detail + ")";
         }
         this.logEvent("Better Containers: " + this.diag.betterContainers);
         this.diagDirty = true;
         this.diagMustSave = true;
      }

      // ---- On-screen status ---------------------------------------------------------

      // Same setup Better Containers uses for its runtime text: the game's font library
      // name, embedded fonts, and the format applied again after every text change.
      // The backing box is plain vector art, so it shows even if the font does not.
      private function createStatus() : void
      {
         this.statusFormat = new TextFormat(STATUS_FONT,TEXT_SIZE,0xFFFFFF,true);
         this.statusBox = new Shape();
         this.statusBox.x = STATUS_X;
         this.statusBox.y = STATUS_Y;
         addChild(this.statusBox);
         this.status = this.makeText();
         this.status.x = STATUS_X + STATUS_PAD;
         this.status.y = STATUS_Y + STATUS_PAD;
         this.status.visible = false;
         this.statusBox.visible = false;
         addChild(this.status);
         this.panelBox = new Shape();
         this.panelBox.visible = false;
         addChild(this.panelBox);
      }

      private function makeText() : TextField
      {
         var field:TextField = new TextField();
         field.embedFonts = true;
         field.antiAliasType = AntiAliasType.ADVANCED;
         field.selectable = false;
         field.mouseEnabled = false;
         field.multiline = false;
         field.wordWrap = false;
         field.autoSize = TextFieldAutoSize.LEFT;
         field.defaultTextFormat = this.statusFormat;
         field.filters = [new GlowFilter(0,1,3,3,2)];
         return field;
      }

      // The status line only shows during normal play, and only when xScal storage could
      // not be reached (nothing would be saved). In shops the price panel shows instead.
      private function applyStatusVisibility() : void
      {
         var show:Boolean = !this.menuOpen() && this.codeObj == null && String(this.diag.codeObject).indexOf("timeout") == 0;
         if(this.status != null)
         {
            this.status.visible = show;
            this.statusBox.visible = show;
         }
      }

      private function onHudMode(mode:String) : void
      {
         var show:Boolean = mode == null || STATUS_HUD_MODES.indexOf(mode) >= 0;
         this.hudMode = mode;
         if(this.diag.hudMode != mode)
         {
            this.diag.hudMode = mode;
            this.logEvent("hudMode " + mode);
            if(show)
            {
               this.reopenTimer.stop();
               this.onMenuClosed();
            }
            else
            {
               if(this.typeData != null)
               {
                  this.visitModes[mode] = true;
               }
               if(this.closedModes[mode] == true)
               {
                  this.reopenTimer.reset();
                  this.reopenTimer.start();
               }
            }
         }
         this.applyStatusVisibility();
         this.refreshPanel();
      }

      // A menu like the last vendor's opened and no type data or item card came: it is
      // most likely the same vendor again, whose data the game did not send twice.
      private function onReopenCheck(e:TimerEvent) : void
      {
         try
         {
            if(!this.menuOpen() || this.closedModes[this.hudMode] != true)
            {
               return;
            }
            if(this.typeData == null)
            {
               this.rewatch(TYPE_PROVIDER,"menu reopened");
               if(this.typeData == null)
               {
                  return;
               }
               this.rewatch(OFFERS_PROVIDER,"menu reopened");
               this.rewatch(INVENTORY_PROVIDER,"menu reopened");
            }
            if(this.cardHandle == 0)
            {
               this.rewatch(CARD_PROVIDER,"menu reopened");
            }
            this.refreshPanel();
         }
         catch(error:Error)
         {
            this.addError("reopen check: " + error.message);
         }
      }

      private function updateStatus() : void
      {
         var storage:String = this.codeObj != null ? "storage ok" : String(this.diag.codeObject);
         this.setStatus(storage + " | vendor events " + (int(this.diag.events[INVENTORY_PROVIDER]) + int(this.diag.events[OFFERS_PROVIDER])) + " | prices " + int(this.diag.recorded));
         this.applyStatusVisibility();
      }

      private function setStatus(text:String) : void
      {
         var boxWidth:Number = NaN;
         var boxHeight:Number = NaN;
         if(this.status == null)
         {
            return;
         }
         // Every provider event updates the status; most change nothing, and laying the
         // text out again each time is wasted work.
         text = "PriceScout " + BUILD + ": " + text;
         if(text == this.statusLine)
         {
            return;
         }
         this.statusLine = text;
         try
         {
            this.status.text = text;
            this.status.setTextFormat(this.statusFormat);
            boxWidth = this.status.textWidth > 0 ? this.status.textWidth + 4 : 360;
            boxHeight = this.status.textHeight > 0 ? this.status.textHeight + 4 : 22;
            this.statusBox.graphics.clear();
            this.statusBox.graphics.beginFill(0,0.55);
            this.statusBox.graphics.drawRect(0,0,boxWidth + STATUS_PAD * 2,boxHeight + STATUS_PAD * 2);
            this.statusBox.graphics.endFill();
            this.diag.statusText = {
               "font":STATUS_FONT,
               "textWidth":this.status.textWidth,
               "textHeight":this.status.textHeight,
               "visible":this.visible && this.status.visible,
               "onStage":this.status.stage != null,
               "alpha":this.alpha
            };
         }
         catch(error:Error)
         {
            this.addError("status text: " + error.message);
         }
      }

      private function addError(text:String) : void
      {
         var errors:Array = this.diag.errors as Array;
         this.diagMustSave = true;
         errors.push(text);
         if(errors.length > MAX_ERRORS)
         {
            errors.shift();
         }
         this.diagDirty = true;
      }

      private function reportFatal(text:String) : void
      {
         this.addError(text);
         this.setStatus(text);
         try
         {
            this.topLevel.displayError("PriceScout: " + text);
         }
         catch(error:Error)
         {
         }
      }

      // ---- Helpers ------------------------------------------------------------------

      private static function nowSeconds() : Number
      {
         return Math.floor(new Date().time / 1000);
      }

      private static function hashText(text:String) : String
      {
         var h:uint = 5381;
         var i:int = 0;
         while(i < text.length)
         {
            h = uint(h * 33) ^ uint(text.charCodeAt(i));
            i++;
         }
         return h.toString(16);
      }

      // Copy of a game data object that is safe to serialize: primitives, nested to depth.
      private static function dump(value:*, depth:int) : *
      {
         var out:Object = null;
         var key:String = null;
         var text:String = null;
         if(value === null || value === undefined)
         {
            return null;
         }
         if(value is Boolean || value is Number)
         {
            return value;
         }
         if(value is String)
         {
            text = String(value);
            return text.length > 120 ? text.substr(0,120) + "..." : text;
         }
         if(value is Array)
         {
            if(depth <= 0)
            {
               return "[array " + (value as Array).length + "]";
            }
            return {
               "arrayLength":(value as Array).length,
               "first":((value as Array).length > 0 ? dump(value[0],depth - 1) : null)
            };
         }
         if(value is Function)
         {
            return "[function]";
         }
         out = {};
         for(key in value)
         {
            out[key] = depth > 0 ? dump(value[key],depth - 1) : typeName(value[key]);
         }
         return out;
      }

      private static function typeName(value:*) : String
      {
         if(value === null || value === undefined)
         {
            return "null";
         }
         if(value is Array)
         {
            return "array";
         }
         return typeof value;
      }

      private static function encode(value:*) : String
      {
         var parts:Array = null;
         var key:String = null;
         var item:* = undefined;
         if(value === null || value === undefined || value is Function)
         {
            return "null";
         }
         if(value is String)
         {
            return quote(String(value));
         }
         if(value is Boolean)
         {
            return value ? "true" : "false";
         }
         if(value is Number)
         {
            return isFinite(value) ? String(value) : "null";
         }
         parts = [];
         if(value is Array)
         {
            for each(item in value)
            {
               parts.push(encode(item));
            }
            return "[" + parts.join(",") + "]";
         }
         for(key in value)
         {
            parts.push(quote(key) + ":" + encode(value[key]));
         }
         return "{" + parts.join(",") + "}";
      }

      private static function quote(text:String) : String
      {
         var out:String = "\"";
         var i:int = 0;
         var code:int = 0;
         var hex:String = null;
         // Most strings need no escaping: return them without the per-character loop.
         if(text.search(NEEDS_ESCAPE) < 0)
         {
            return "\"" + text + "\"";
         }
         while(i < text.length)
         {
            code = text.charCodeAt(i);
            if(code == 34)
            {
               out += "\\\"";
            }
            else if(code == 92)
            {
               out += "\\\\";
            }
            else if(code < 32)
            {
               hex = code.toString(16);
               while(hex.length < 4)
               {
                  hex = "0" + hex;
               }
               out += "\\u" + hex;
            }
            else
            {
               out += text.charAt(i);
            }
            i++;
         }
         return out + "\"";
      }

      // Reads a big JSON object a slice at a time: call readSlice until it returns true, then
      // use reader.doc. It takes the members of the object, and of the objects directly in
      // it, one per step. With onItem, the inner members go to onItem(section, key, value)
      // instead of into doc.
      //   The text is read through a short window: finding a character far into a long
      // string can mean counting from its start, which made a big history very slow to read.
      private static function beginRead(text:String, onItem:Function = null) : Object
      {
         return {
            "text":text,
            "length":text.length,
            "onItem":onItem,
            "base":0,
            "size":READ_WINDOW,
            "window":null,
            "pos":0,
            "backslash":-1,
            "doc":null,
            "inner":null,
            "section":null,
            "first":true,
            "found":null,
            "key":null,
            "value":null,
            "done":false
         };
      }

      // Reads until deadline. True once the whole object is read; throws if it is not JSON.
      private function readSlice(reader:Object, deadline:int) : Boolean
      {
         while(reader.done != true)
         {
            if(getTimer() >= deadline)
            {
               return false;
            }
            this.readStep(reader);
         }
         return true;
      }

      private function readStep(reader:Object) : void
      {
         var start:int = int(reader.pos);
         if(reader.window == null)
         {
            reader.window = reader.text.substr(reader.base,reader.size);
            reader.backslash = -1;
         }
         this.jsonText = reader.window;
         this.jsonPos = start;
         this.jsonBackslash = int(reader.backslash);
         try
         {
            this.readMember(reader);
         }
         catch(error:Error)
         {
            if(int(reader.base) + this.jsonText.length >= int(reader.length))
            {
               throw new Error(error.message + " of the part from " + reader.base);
            }
            // Most likely cut off by the end of the window: read it again from a window
            // that starts at it, or from a longer one if this one already did.
            reader.size = start > 0 ? READ_WINDOW : int(reader.size) * 2;
            reader.base = int(reader.base) + start;
            reader.pos = 0;
            reader.window = null;
            return;
         }
         reader.pos = this.jsonPos;
         reader.backslash = this.jsonBackslash;
         if(reader.found == "start")
         {
            reader.doc = {};
         }
         else if(reader.found == "open")
         {
            reader.inner = {};
            reader.section = reader.key;
            reader.doc[reader.key] = reader.inner;
            reader.first = true;
         }
         else if(reader.found == "close")
         {
            reader.done = reader.inner == null;
            reader.inner = null;
            reader.first = false;
         }
         else
         {
            reader.first = false;
            if(reader.inner == null)
            {
               reader.doc[reader.key] = reader.value;
            }
            else if(reader.onItem != null)
            {
               reader.onItem(reader.section,reader.key,reader.value);
            }
            else
            {
               reader.inner[reader.key] = reader.value;
            }
         }
      }

      // Parses the next piece at jsonPos into found, key and value, and changes nothing else,
      // so readStep can try it again. Throws when it is not all in the window.
      private function readMember(reader:Object) : void
      {
         var c:String = null;
         this.jsonSpace();
         c = this.jsonText.charAt(this.jsonPos);
         if(reader.doc == null)
         {
            if(c != "{")
            {
               throw new Error("JSON: expected { at " + this.jsonPos);
            }
            this.jsonPos++;
            reader.found = "start";
            return;
         }
         if(c == "}")
         {
            this.jsonPos++;
            if(reader.inner == null)
            {
               this.jsonSpace();
               if(this.jsonPos != this.jsonText.length || int(reader.base) + this.jsonPos != int(reader.length))
               {
                  throw new Error("JSON: trailing text at " + this.jsonPos);
               }
            }
            reader.found = "close";
            return;
         }
         if(reader.first != true)
         {
            if(c != ",")
            {
               throw new Error("JSON: expected , or } at " + this.jsonPos);
            }
            this.jsonPos++;
            this.jsonSpace();
         }
         reader.key = this.jsonString();
         this.jsonSpace();
         if(this.jsonText.charAt(this.jsonPos) != ":")
         {
            throw new Error("JSON: expected : at " + this.jsonPos);
         }
         this.jsonPos++;
         this.jsonSpace();
         if(reader.inner == null && this.jsonText.charAt(this.jsonPos) == "{")
         {
            this.jsonPos++;
            reader.found = "open";
            return;
         }
         reader.value = reader.inner != null && reader.onItem != null ? this.jsonPrices() : this.jsonValue();
         // What follows shows the value is whole: a number could be cut in two.
         this.jsonSpace();
         c = this.jsonText.charAt(this.jsonPos);
         if(c != "," && c != "}")
         {
            throw new Error("JSON: expected , or } at " + this.jsonPos);
         }
         reader.found = "member";
      }

      // An item's [[time,price,count,"vendor",menuType],...] as PriceScout writes it, split
      // natively, which takes far fewer steps than reading each character. Anything else
      // is left to jsonValue.
      private function jsonPrices() : *
      {
         var start:int = this.jsonPos;
         var end:int = 0;
         var body:String = null;
         var row:String = null;
         var rows:Array = null;
         var fields:Array = null;
         var vendor:String = null;
         var out:Array = [];
         if(this.jsonText.substr(start,2) != "[[")
         {
            return this.jsonValue();
         }
         end = this.jsonText.indexOf("]]",start);
         if(end < 0)
         {
            return this.jsonValue();
         }
         body = this.jsonText.substring(start + 2,end);
         if(body.indexOf("\\") >= 0)
         {
            return this.jsonValue();
         }
         rows = body.split("],[");
         for each(row in rows)
         {
            fields = row.split(",");
            if(fields.length != 5)
            {
               return this.jsonValue();
            }
            vendor = fields[3];
            if(vendor.length < 2 || vendor.charAt(0) != "\"" || vendor.indexOf("\"",1) != vendor.length - 1 || fields[0] == "" || fields[1] == "" || fields[2] == "" || fields[4] == "" || isNaN(Number(fields[0])) || isNaN(Number(fields[1])) || isNaN(Number(fields[2])) || isNaN(Number(fields[4])))
            {
               return this.jsonValue();
            }
            out.push([Number(fields[0]),Number(fields[1]),Number(fields[2]),vendor.substring(1,vendor.length - 1),Number(fields[4])]);
         }
         this.jsonPos = end + 2;
         return out;
      }

      // Small JSON reader; Scaleform has no native JSON class.
      private function parseJson(text:String) : *
      {
         var value:* = undefined;
         this.jsonText = text;
         this.jsonPos = 0;
         this.jsonBackslash = -1;
         value = this.jsonValue();
         this.jsonSpace();
         if(this.jsonPos != this.jsonText.length)
         {
            throw new Error("JSON: trailing text at " + this.jsonPos);
         }
         return value;
      }

      private function jsonSpace() : void
      {
         var c:String = null;
         while(this.jsonPos < this.jsonText.length)
         {
            c = this.jsonText.charAt(this.jsonPos);
            if(c != " " && c != "\t" && c != "\n" && c != "\r")
            {
               return;
            }
            this.jsonPos++;
         }
      }

      private function jsonValue() : *
      {
         var c:String = null;
         this.jsonSpace();
         c = this.jsonText.charAt(this.jsonPos);
         if(c == "{")
         {
            return this.jsonObject();
         }
         if(c == "[")
         {
            return this.jsonArray();
         }
         if(c == "\"")
         {
            return this.jsonString();
         }
         if(this.jsonText.substr(this.jsonPos,4) == "true")
         {
            this.jsonPos += 4;
            return true;
         }
         if(this.jsonText.substr(this.jsonPos,5) == "false")
         {
            this.jsonPos += 5;
            return false;
         }
         if(this.jsonText.substr(this.jsonPos,4) == "null")
         {
            this.jsonPos += 4;
            return null;
         }
         return this.jsonNumber();
      }

      private function jsonObject() : Object
      {
         var out:Object = {};
         var key:String = null;
         this.jsonPos++;
         this.jsonSpace();
         if(this.jsonText.charAt(this.jsonPos) == "}")
         {
            this.jsonPos++;
            return out;
         }
         while(true)
         {
            this.jsonSpace();
            key = this.jsonString();
            this.jsonSpace();
            if(this.jsonText.charAt(this.jsonPos) != ":")
            {
               throw new Error("JSON: expected : at " + this.jsonPos);
            }
            this.jsonPos++;
            out[key] = this.jsonValue();
            this.jsonSpace();
            if(this.jsonText.charAt(this.jsonPos) == ",")
            {
               this.jsonPos++;
               continue;
            }
            if(this.jsonText.charAt(this.jsonPos) == "}")
            {
               this.jsonPos++;
               return out;
            }
            throw new Error("JSON: expected , or } at " + this.jsonPos);
         }
         return out;
      }

      private function jsonArray() : Array
      {
         var out:Array = [];
         this.jsonPos++;
         this.jsonSpace();
         if(this.jsonText.charAt(this.jsonPos) == "]")
         {
            this.jsonPos++;
            return out;
         }
         while(true)
         {
            out.push(this.jsonValue());
            this.jsonSpace();
            if(this.jsonText.charAt(this.jsonPos) == ",")
            {
               this.jsonPos++;
               continue;
            }
            if(this.jsonText.charAt(this.jsonPos) == "]")
            {
               this.jsonPos++;
               return out;
            }
            throw new Error("JSON: expected , or ] at " + this.jsonPos);
         }
         return out;
      }

      // Copies each run of plain characters in one substring, stopping only at the closing
      // quote or a backslash; building strings a character at a time is slow in Scaleform.
      private function jsonString() : String
      {
         var out:String = "";
         var c:String = null;
         var close:int = 0;
         if(this.jsonText.charAt(this.jsonPos) != "\"")
         {
            throw new Error("JSON: expected string at " + this.jsonPos);
         }
         this.jsonPos++;
         while(true)
         {
            close = this.jsonText.indexOf("\"",this.jsonPos);
            if(close < 0)
            {
               throw new Error("JSON: unterminated string");
            }
            // The next backslash is found once and reused until passed, so plain text is
            // not rescanned for each string.
            if(this.jsonBackslash < this.jsonPos)
            {
               this.jsonBackslash = this.jsonText.indexOf("\\",this.jsonPos);
               if(this.jsonBackslash < 0)
               {
                  this.jsonBackslash = this.jsonText.length;
               }
            }
            if(this.jsonBackslash > close)
            {
               out += this.jsonText.substring(this.jsonPos,close);
               this.jsonPos = close + 1;
               return out;
            }
            out += this.jsonText.substring(this.jsonPos,this.jsonBackslash);
            this.jsonPos = this.jsonBackslash + 1;
            c = this.jsonText.charAt(this.jsonPos++);
            if(c == "u")
            {
               out += String.fromCharCode(parseInt(this.jsonText.substr(this.jsonPos,4),16));
               this.jsonPos += 4;
            }
            else if(c == "n")
            {
               out += "\n";
            }
            else if(c == "r")
            {
               out += "\r";
            }
            else if(c == "t")
            {
               out += "\t";
            }
            else if(c == "b")
            {
               out += "\b";
            }
            else if(c == "f")
            {
               out += "\f";
            }
            else
            {
               out += c;
            }
         }
         throw new Error("JSON: unterminated string");
      }

      private function jsonNumber() : Number
      {
         var start:int = this.jsonPos;
         var value:Number = NaN;
         while(this.jsonPos < this.jsonText.length && "+-0123456789.eE".indexOf(this.jsonText.charAt(this.jsonPos)) >= 0)
         {
            this.jsonPos++;
         }
         value = Number(this.jsonText.substring(start,this.jsonPos));
         if(start == this.jsonPos || isNaN(value))
         {
            throw new Error("JSON: bad value at " + start);
         }
         return value;
      }
   }
}
