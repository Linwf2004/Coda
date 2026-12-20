import WidgetKit
import SwiftUI
import AppIntents

// 每日推荐小组件（播放器样式）：每日推荐歌单封面 + 歌名/歌手/歌词 +
// 上一首/播放暂停/下一首，顶部左右箭头循环切换平台（WidgetKit 不支持滑动）。
// 数据：共享容器 daily-widget.json（主 App 导出器写），平台完全动态。
// 控件全走 AppIntent 写 daily-command.txt + Darwin 通知，不走 URL scheme，
// 不弹「在 Coda 中打开」。复用同模块 groupID / wlog / AdaptiveBG /
// Image.accentedFullColor() / TogglePlayIntent。

struct DailyFlexID:Decodable{
 let value:String
 init(from decoder:Decoder)throws{
  let c=try decoder.singleValueContainer()
  if let s=try? c.decode(String.self){ value=s }
  else if let i=try? c.decode(Int.self){ value=String(i) }
  else if let d=try? c.decode(Double.self){ value=d == d.rounded() ? String(Int(d)) : String(d) }
  else{ value="" }
 }
 init(value:String){ self.value=value }
}
struct DailyFileTrack:Decodable{
 let id:DailyFlexID; let name:String; let artist:String; let coverFile:String?; let lyric:String
 enum CodingKeys:String,CodingKey{case id,name,artist,coverFile,lyric}
 init(from decoder:Decoder)throws{
  let c=try decoder.container(keyedBy:CodingKeys.self)
  id=(try? c.decode(DailyFlexID.self,forKey:.id)) ?? DailyFlexID(value:"")
  name=(try? c.decode(String.self,forKey:.name)) ?? ""
  artist=(try? c.decode(String.self,forKey:.artist)) ?? ""
  coverFile=try? c.decodeIfPresent(String.self,forKey:.coverFile)
  lyric=(try? c.decode(String.self,forKey:.lyric)) ?? ""
 }
}
struct DailyFilePlatform:Decodable{
 let id:DailyFlexID; let name:String; let playlistCoverFile:String?; let tracks:[DailyFileTrack]
 enum CodingKeys:String,CodingKey{case id,name,playlistCoverFile,tracks}
 init(from decoder:Decoder)throws{
  let c=try decoder.container(keyedBy:CodingKeys.self)
  id=(try? c.decode(DailyFlexID.self,forKey:.id)) ?? DailyFlexID(value:"")
  name=(try? c.decode(String.self,forKey:.name)) ?? ""
  playlistCoverFile=try? c.decodeIfPresent(String.self,forKey:.playlistCoverFile)
  tracks=(try? c.decode([DailyFileTrack].self,forKey:.tracks)) ?? []
 }
}
struct DailyFile:Decodable{
 let date:String; let platforms:[DailyFilePlatform]
 enum CodingKeys:String,CodingKey{case date,platforms}
 init(from decoder:Decoder)throws{
  let c=try decoder.container(keyedBy:CodingKeys.self)
  date=(try? c.decode(String.self,forKey:.date)) ?? ""
  platforms=(try? c.decode([DailyFilePlatform].self,forKey:.platforms)) ?? []
 }
}

struct DailyTrackItem:Identifiable{
 let id:String; let name:String; let artist:String; let cover:UIImage?; let lyric:String
}
struct DailyPlatformItem:Identifiable{ let id:String; let name:String }
struct DailyEntry:TimelineEntry{
 let date:Date
 var relevance:TimelineEntryRelevance?{TimelineEntryRelevance(score:90)}
 let hasData:Bool; let fileDate:String; let isStale:Bool
 let platforms:[DailyPlatformItem]
 let selectedID:String; let selectedName:String; let selectedIndex:Int
 let tracks:[DailyTrackItem]
 let playlistCover:UIImage?
 let queueIndex:Int
 let layout:String; let tapAction:String
 let playing:Bool; let nowTitle:String; let nowArtist:String; let pending:Bool
}

// MARK: - Intents

func dailyWriteCommand(_ action:String,provider:String,index:Int){
 let stamp=Date().timeIntervalSince1970
 let d=UserDefaults(suiteName:groupID)
 // 防抖：0.8 秒内重复点按只发一条，避免命令堆积卡死。
 let stampKey="dailyWidget.lastCommandStamp.\(action)"
 if stamp-(d?.double(forKey:stampKey) ?? 0) < 0.35 { return }
 d?.set(stamp,forKey:stampKey)
 if let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID){
  try? "\(stamp) \(action) \(provider) \(index)".write(
   to:dir.appendingPathComponent("daily-command.txt"),atomically:true,encoding:.utf8)
 }
 CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
  CFNotificationName("coda.daily.command" as CFString),nil,nil,true)
 wlog("daily command \(action) provider=\(provider) index=\(index)")
}

// 乐观更新：点切歌/播放瞬间先把目标歌名歌手写进共享组再 reload，
 // 不等宿主 resolve 完，歌名立刻变；宿主真正切过去后还会再发布校正。
func dailyOptimistic(provider:String,index:Int){
 let d=UserDefaults(suiteName:groupID)
 guard let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID),
       let data=try? Data(contentsOf:dir.appendingPathComponent("daily-widget.json")),
       let file=try? JSONDecoder().decode(DailyFile.self,from:data),
       let plat=file.platforms.first(where:{$0.id.value == provider}),
       plat.tracks.indices.contains(index) else{ return }
 let t=plat.tracks[index]
 if !t.name.isEmpty{ d?.set(t.name,forKey:"title"); d?.set(t.artist,forKey:"artist") }
 d?.set(Date().timeIntervalSince1970,forKey:"dailyWidget.nowStamp"); d?.synchronize()
}

struct SwitchPlatformIntent:AppIntent{
 static var title:LocalizedStringResource="切换每日推荐平台"
 static var isDiscoverable=false
 static var openAppWhenRun:Bool=false
 @Parameter(title:"平台") var providerID:String
 init(){ providerID="" }
 init(providerID:String){ self.providerID=providerID }
 func perform()async throws->some IntentResult{
  let d=UserDefaults(suiteName:groupID)
  if !providerID.isEmpty{ d?.set(providerID,forKey:"dailyWidget.selectedProvider"); d?.synchronize() }
  WidgetCenter.shared.reloadTimelines(ofKind:"CodaDailyWidget")
  return .result()
 }
}

// 未播放时点播放：AudioPlaybackIntent 后台执行，不打开界面直接出声。
// 系统为音频 intent 后台拉起宿主进程，命令文件由主 App 启动回调消费。
struct DailyPlayIntent:AudioPlaybackIntent{
 static var title:LocalizedStringResource="播放每日推荐"
 static var isDiscoverable=false
 static var openAppWhenRun:Bool=false
 @Parameter(title:"平台") var providerID:String
 @Parameter(title:"位置") var index:Int
 init(){ providerID=""; index=0 }
 init(providerID:String,index:Int){ self.providerID=providerID; self.index=index }
 func perform()async throws->some IntentResult{
  // 乐观反馈：先让小组件显示加载态，冷启动慢也不像没反应；主 App 执行完清除。
  let d=UserDefaults(suiteName:groupID)
  d?.set(Date().timeIntervalSince1970,forKey:"dailyWidget.pendingPlayStamp"); d?.synchronize()
  dailyOptimistic(provider:providerID,index:index)
  dailyWriteCommand("playDaily",provider:providerID,index:index)
  WidgetCenter.shared.reloadTimelines(ofKind:"CodaDailyWidget")
  // 冷启动等宿主后台初始化播起来（最多约 10 秒），避免 intent 立即结束
  // 系统把刚拉起的宿主进程回收；已在播放则立刻返回。
  for _ in 0..<12{
   if d?.bool(forKey:"playing") == true{ break }
   try? await Task.sleep(nanoseconds:500_000_000)
  }
  WidgetCenter.shared.reloadTimelines(ofKind:"CodaDailyWidget")
  return .result()
 }
}

// 上一首/下一首：播放中发命令控制当前播放；未播放只挪日推队列位置。
struct DailyPauseIntent:AudioPlaybackIntent{
 static var title:LocalizedStringResource="暂停"
 static var isDiscoverable=false
 static var openAppWhenRun:Bool=false
 init(){}
 func perform()async throws->some IntentResult{
  let d=UserDefaults(suiteName:groupID)
  d?.set(false,forKey:"playing"); d?.synchronize()
  dailyWriteCommand("toggle",provider:"",index:0)
  WidgetCenter.shared.reloadTimelines(ofKind:"CodaDailyWidget")
  return .result()
 }
}

struct DailyStepIntent:AudioPlaybackIntent{
 static var title:LocalizedStringResource="每日推荐切歌"
 static var isDiscoverable=false
 static var openAppWhenRun:Bool=false
 @Parameter(title:"方向") var delta:Int
 @Parameter(title:"平台") var providerID:String
 @Parameter(title:"总数") var total:Int
 init(){ delta=1; providerID=""; total=0 }
 init(delta:Int,providerID:String,total:Int){ self.delta=delta; self.providerID=providerID; self.total=total }
 func perform()async throws->some IntentResult{
  let d=UserDefaults(suiteName:groupID)
  let key="dailyWidget.queueIndex.\(providerID)"
  let cur=d?.integer(forKey:key) ?? 0
  let next=total>0 ? (cur+delta+total)%total : 0
  d?.set(next,forKey:key); d?.synchronize()
  if d?.bool(forKey:"playing") == true{
   dailyOptimistic(provider:providerID,index:next)
   dailyWriteCommand(delta>0 ? "next" : "previous",provider:providerID,index:next)
  }
  WidgetCenter.shared.reloadTimelines(ofKind:"CodaDailyWidget")
  return .result()
 }
}

// MARK: - Provider

var lastDailyLog=""
struct DailyProvider:TimelineProvider{
 func todayString(_ date:Date)->String{
  // 与导出器同一口径：Asia/Shanghai 凌晨 6 点换日。
  var cal=Calendar(identifier:.gregorian)
  cal.timeZone=TimeZone(identifier:"Asia/Shanghai") ?? .current
  let f=DateFormatter(); f.calendar=cal; f.timeZone=cal.timeZone
  f.locale=Locale(identifier:"en_US_POSIX"); f.dateFormat="yyyy-MM-dd"
  return f.string(from:cal.startOfDay(for:date.addingTimeInterval(-6*3600)))
 }
 func loadCover(_ coverFile:String?)->UIImage?{
  guard let coverFile=coverFile,!coverFile.isEmpty,
        let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID)
  else{ return nil }
  let rel=coverFile.hasPrefix("/") ? String(coverFile.dropFirst()) : coverFile
  let url=rel.contains("/") ? dir.appendingPathComponent(rel)
                            : dir.appendingPathComponent("daily-covers").appendingPathComponent(rel)
  guard let data=try? Data(contentsOf:url),let raw=UIImage(data:data) else{ return nil }
  let maxPx:CGFloat=360; let px=max(raw.size.width,raw.size.height)*raw.scale
  if px>maxPx{ let sc=maxPx/px; let sz=CGSize(width:raw.size.width*sc,height:raw.size.height*sc)
   return UIGraphicsImageRenderer(size:sz).image{_ in raw.draw(in:CGRect(origin:.zero,size:sz))}
  }
  return raw
 }
 func emptyEntry(_ date:Date,layout:String,tapAction:String)->DailyEntry{
  DailyEntry(date:date,hasData:false,fileDate:"",isStale:false,platforms:[],
             selectedID:"",selectedName:"",selectedIndex:0,tracks:[],playlistCover:nil,
             queueIndex:0,layout:layout,tapAction:tapAction,playing:false,nowTitle:"",nowArtist:"",pending:false)
 }
 func load(_ date:Date)->DailyEntry{
  let d=UserDefaults(suiteName:groupID)
  let rawLayout=d?.string(forKey:"dailyWidget.layout") ?? "player"
  let layout=["player","list3","list4","list5","grid"].contains(rawLayout) ? rawLayout : "player"
  let tapAction=(d?.string(forKey:"dailyWidget.tapAction") == "open") ? "open" : "play"
  let hidden=Set(d?.stringArray(forKey:"dailyWidget.hiddenProviders") ?? [])
  let playing=d?.bool(forKey:"playing") ?? false
  let nowTitle=d?.string(forKey:"title") ?? ""
  let nowArtist=d?.string(forKey:"artist") ?? ""
  guard let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID),
        let data=try? Data(contentsOf:dir.appendingPathComponent("daily-widget.json")),
        let file=try? JSONDecoder().decode(DailyFile.self,from:data)
  else{ return emptyEntry(date,layout:layout,tapAction:tapAction) }
  let visible=file.platforms.filter{!hidden.contains($0.id.value)}
  guard !visible.isEmpty else{
   var e=emptyEntry(date,layout:layout,tapAction:tapAction)
   e=DailyEntry(date:date,hasData:false,fileDate:file.date,isStale:file.date != todayString(date),
                platforms:[],selectedID:"",selectedName:"",selectedIndex:0,tracks:[],playlistCover:nil,
                queueIndex:0,layout:layout,tapAction:tapAction,playing:playing,nowTitle:nowTitle,nowArtist:nowArtist,pending:false)
   return e
  }
  let wanted=[d?.string(forKey:"dailyWidget.selectedProvider"),
              d?.string(forKey:"dailyWidget.defaultProvider")].compactMap{$0}
  var selected=visible[0]
  for w in wanted{ if let hit=visible.first(where:{$0.id.value == w}){ selected=hit; break } }
  let selIdx=visible.firstIndex(where:{$0.id.value == selected.id.value}) ?? 0
  let tracks=selected.tracks.map{
   DailyTrackItem(id:$0.id.value,name:$0.name,artist:$0.artist,cover:loadCover($0.coverFile),lyric:$0.lyric)
  }
  let qRaw=d?.integer(forKey:"dailyWidget.queueIndex.\(selected.id.value)") ?? 0
  let q=tracks.isEmpty ? 0 : min(max(qRaw,0),tracks.count-1)
  let stale=file.date != todayString(date)
  let key="\(file.date)|\(selected.id.value)|\(q)|\(playing)|\(nowTitle)|\(layout)"
  if key != lastDailyLog{ lastDailyLog=key
   wlog("daily provider date=\(file.date) stale=\(stale) selected=\(selected.id.value) q=\(q)/\(tracks.count) playing=\(playing) layout=\(layout)") }
  // 播放中封面跟当前歌走（导出 tracks[q] 封面优先，其次 WidgetBridge
  // 的 coverName），不再永远是歌单封面——小号封面小，静态封面+
  // 截断歌名看起来像切歌没刷新。未播放仍显示每日推荐歌单封面。
  let bridgeCover=loadCover(d?.string(forKey:"coverName"))
  let trackCover=tracks.indices.contains(q) ? tracks[q].cover : nil
  let cover=playing ? (trackCover ?? bridgeCover ?? loadCover(selected.playlistCoverFile))
                    : loadCover(selected.playlistCoverFile)
  return DailyEntry(date:date,hasData:true,fileDate:file.date,isStale:stale,
                    platforms:visible.map{DailyPlatformItem(id:$0.id.value,name:$0.name)},
                    selectedID:selected.id.value,selectedName:selected.name,selectedIndex:selIdx,
                    tracks:tracks,playlistCover:cover,
                    queueIndex:q,layout:layout,tapAction:tapAction,
                    playing:playing,nowTitle:nowTitle,nowArtist:nowArtist,
                    pending:(d?.double(forKey:"dailyWidget.pendingPlayStamp") ?? 0) > Date().timeIntervalSince1970-12)
 }
 func placeholder(in context:Context)->DailyEntry{
  DailyEntry(date:Date(),hasData:true,fileDate:"",isStale:false,
             platforms:[DailyPlatformItem(id:"",name:"每日推荐")],
             selectedID:"",selectedName:"每日推荐",selectedIndex:0,
             tracks:[DailyTrackItem(id:"0",name:"每日推荐歌曲",artist:"Coda",cover:nil,lyric:"")],
             playlistCover:nil,queueIndex:0,layout:"player",tapAction:"play",
             playing:false,nowTitle:"",nowArtist:"",pending:false)
 }
 func getSnapshot(in context:Context,completion:@escaping(DailyEntry)->Void){ completion(load(Date())) }
 func getTimeline(in context:Context,completion:@escaping(Timeline<DailyEntry>)->Void){
  let now=Date(); let e=load(now)
  let cal=Calendar.current
  let tomorrow=cal.date(byAdding:.day,value:1,to:cal.startOfDay(for:now)) ?? now.addingTimeInterval(86400)
  let policyDate=min(tomorrow.addingTimeInterval(300),now.addingTimeInterval(900))
  completion(Timeline(entries:[e],policy:.after(policyDate)))
 }
}

// MARK: - View

func dailyTrackURL(provider:String,trackID:String,tapAction:String)->URL{
 var c=URLComponents(); c.scheme="coda-widget"; c.host="daily"
 var q=[URLQueryItem(name:"provider",value:provider),URLQueryItem(name:"id",value:trackID)]
 if tapAction == "open"{ q.append(URLQueryItem(name:"action",value:"open")) }
 c.queryItems=q
 return c.url ?? URL(string:"coda-widget://open")!
}

struct DailyCoverView:View{
 var cover:UIImage?; var corner:CGFloat
 var body:some View{
  if let cover=cover{
   Image(uiImage:cover).accentedFullColor()
    .clipShape(RoundedRectangle(cornerRadius:corner,style:.continuous))
  }else{
   RoundedRectangle(cornerRadius:corner,style:.continuous)
    .fill(LinearGradient(colors:[Color.accentColor.opacity(0.75),Color.purple.opacity(0.65)],
                         startPoint:.topLeading,endPoint:.bottomTrailing))
    .overlay(Image(systemName:"music.note").font(.system(size:26,weight:.medium)).foregroundColor(.white.opacity(0.9)))
  }
 }
}

extension UIImage{
 // 封面主色（中心区域平均色），给背景融色渐变用。
 var dailyAverageColor:Color{
  guard let cg=cgImage else{ return .accentColor }
  var px=[UInt8](repeating:0,count:4)
  guard let ctx=CGContext(data:&px,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
                          space:CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
  else{ return .accentColor }
  ctx.draw(cg,in:CGRect(x:0,y:0,width:1,height:1))
  return Color(red:Double(px[0])/255,green:Double(px[1])/255,blue:Double(px[2])/255)
 }
}

struct DailyWidgetView:View{
 var entry:DailyEntry
 @Environment(\.widgetFamily) var family
 @Environment(\.colorScheme) var scheme
 var fg:Color{scheme == .dark ? .white : .black}
 var tint:Color{entry.playlistCover?.dailyAverageColor ?? .accentColor}
 var bgGradient:LinearGradient{
  LinearGradient(colors:[tint.opacity(scheme == .dark ? 0.55 : 0.38),
                         tint.opacity(scheme == .dark ? 0.22 : 0.14),
                         (scheme == .dark ? Color.black : Color.white).opacity(0.92)],
                 startPoint:.topLeading,endPoint:.bottomTrailing)
 }
 var current:DailyTrackItem?{entry.tracks.indices.contains(entry.queueIndex) ? entry.tracks[entry.queueIndex] : entry.tracks.first}
 var displayTitle:String{entry.playing && !entry.nowTitle.isEmpty ? entry.nowTitle : (current?.name ?? "暂无推荐")}
 var displayArtist:String{entry.playing && !entry.nowArtist.isEmpty ? entry.nowArtist : (current?.artist ?? "")}
 var lyricLine:String{
  if let l=current?.lyric,!l.isEmpty,!entry.playing{ return l }
  return "\(entry.selectedName) · 今日推荐"
 }
 var staleLabel:String{
  let p=entry.fileDate.split(separator:"-")
  return p.count == 3 ? "\(p[1])-\(p[2])" : entry.fileDate
 }
 var prevProviderID:String{
  let n=entry.platforms.count
  return n>0 ? entry.platforms[(entry.selectedIndex-1+n)%n].id : entry.selectedID
 }
 var nextProviderID:String{
  let n=entry.platforms.count
  return n>0 ? entry.platforms[(entry.selectedIndex+1)%n].id : entry.selectedID
 }

 var body:some View{
  Group{
   if !entry.hasData{ emptyView }
   else if entry.layout != "player" && family == .systemMedium{ listView }
   else if family == .systemMedium{ mediumPlayer }
   else{ smallPlayer }
  }
  .frame(maxWidth:.infinity,maxHeight:.infinity)
  .padding(.horizontal,14).padding(.vertical,12)
  .modifier(AdaptiveBG(bg:scheme == .dark ? .black : .white))
  .background(bgGradient)
 }

 var emptyView:some View{
  VStack(spacing:6){
   Image(systemName:"calendar.badge.clock").font(.system(size:28)).foregroundColor(.secondary)
   Text("暂无每日推荐").font(.system(size:14,weight:.semibold)).foregroundColor(fg)
   Text(entry.fileDate.isEmpty ? "打开 Coda 生成今日推荐" : "数据日期 \(entry.fileDate)，打开 Coda 刷新")
    .font(.system(size:11)).foregroundColor(.secondary).lineLimit(2).multilineTextAlignment(.center)
  }
 }

 // 顶部：‹ 平台名 › + 小圆点
 var platformBar:some View{
  VStack(spacing:3){
   HStack(spacing:10){
    Button(intent:SwitchPlatformIntent(providerID:prevProviderID)){
     Image(systemName:"chevron.left").font(.system(size:12,weight:.bold)).foregroundColor(fg)
      .frame(width:26,height:26).background(Circle().fill(.ultraThinMaterial))
      .overlay(Circle().stroke(Color.white.opacity(0.25),lineWidth:0.5))
    }.buttonStyle(.plain)
    Text(entry.selectedName).font(.system(size:13,weight:.semibold)).foregroundColor(fg).lineLimit(1)
    if entry.isStale && !entry.fileDate.isEmpty{
     Text(staleLabel).font(.system(size:10,weight:.medium)).foregroundColor(.orange)
    }
    Button(intent:SwitchPlatformIntent(providerID:nextProviderID)){
     Image(systemName:"chevron.right").font(.system(size:12,weight:.bold)).foregroundColor(fg)
      .frame(width:26,height:26).background(Circle().fill(.ultraThinMaterial))
      .overlay(Circle().stroke(Color.white.opacity(0.25),lineWidth:0.5))
    }.buttonStyle(.plain)
   }
   if entry.platforms.count>1{
    HStack(spacing:4){
     ForEach(Array(entry.platforms.enumerated()),id:\.offset){i,_ in
      Circle().fill(i == entry.selectedIndex ? Color.accentColor : Color.secondary.opacity(0.35))
       .frame(width:i == entry.selectedIndex ? 6 : 5,height:i == entry.selectedIndex ? 6 : 5)
     }
    }
   }
  }
 }

 func glassButton(_ icon:String,size:CGFloat,iconSize:CGFloat)->some View{
  Image(systemName:icon).font(.system(size:iconSize,weight:.semibold)).foregroundColor(fg)
   .frame(width:size,height:size).background(Circle().fill(.ultraThinMaterial))
   .overlay(Circle().stroke(Color.white.opacity(0.28),lineWidth:0.5))
   .shadow(color:.black.opacity(0.12),radius:4,y:2)
 }

 var controls:some View{
  HStack(spacing:16){
   Button(intent:DailyStepIntent(delta:-1,providerID:entry.selectedID,total:entry.tracks.count)){
    glassButton("backward.fill",size:36,iconSize:14)
   }.buttonStyle(.plain)
   if entry.pending && !entry.playing{
    Button(intent:DailyPlayIntent(providerID:entry.selectedID,index:entry.queueIndex)){
     glassButton("hourglass",size:46,iconSize:18).opacity(0.7)
    }.buttonStyle(.plain)
   }else if entry.playing{
    Button(intent:DailyPauseIntent()){ glassButton("pause.fill",size:46,iconSize:18) }.buttonStyle(.plain)
   }else{
    Button(intent:DailyPlayIntent(providerID:entry.selectedID,index:entry.queueIndex)){
     glassButton("play.fill",size:46,iconSize:18)
    }.buttonStyle(.plain)
   }
   Button(intent:DailyStepIntent(delta:1,providerID:entry.selectedID,total:entry.tracks.count)){
    glassButton("forward.fill",size:36,iconSize:14)
   }.buttonStyle(.plain)
  }
 }

 var coverWithBadge:some View{
  DailyCoverView(cover:entry.playlistCover,corner:14)
   .shadow(color:.black.opacity(0.28),radius:8,y:4)
   .overlay(alignment:.bottomLeading){
    Text("每日推荐 · \(staleLabel.isEmpty ? "今日" : staleLabel)")
     .font(.system(size:9,weight:.semibold)).foregroundColor(.white)
     .padding(.horizontal,6).padding(.vertical,3)
     .background(Capsule().fill(.ultraThinMaterial))
     .padding(6)
   }
 }

 var mediumPlayer:some View{
  VStack(spacing:8){
   platformBar
   HStack(alignment:.center,spacing:14){
    coverWithBadge.frame(width:86,height:86)
    VStack(alignment:.leading,spacing:3){
     Text(displayTitle).font(.system(size:16,weight:.bold)).foregroundColor(fg).lineLimit(1)
     Text(displayArtist).font(.system(size:12)).foregroundColor(.secondary).lineLimit(1)
     Text(lyricLine).font(.system(size:11)).foregroundColor(.secondary.opacity(0.85)).lineLimit(1)
    }
    Spacer(minLength:0)
    VStack(alignment:.trailing,spacing:6){
     controls
     Text("\(entry.queueIndex+1) / \(max(entry.tracks.count,1))")
      .font(.system(size:10,weight:.medium)).foregroundColor(.secondary)
    }
   }
   Spacer(minLength:0)
  }
 }

 var smallPlayer:some View{
  VStack(spacing:7){
   platformBar
   HStack(spacing:10){
    coverWithBadge.frame(width:52,height:52)
    VStack(alignment:.leading,spacing:2){
     Text(displayTitle).font(.system(size:13,weight:.bold)).foregroundColor(fg).lineLimit(1)
     Text(displayArtist).font(.system(size:11)).foregroundColor(.secondary).lineLimit(1)
     Text("\(entry.queueIndex+1) / \(max(entry.tracks.count,1))")
      .font(.system(size:9,weight:.medium)).foregroundColor(.secondary)
    }
    Spacer(minLength:0)
   }
   controls
  }
 }

 // 设置里选了列表/封面格时保留旧布局（顶部仍为箭头切换）。
 var listView:some View{
  VStack(alignment:.leading,spacing:8){
   platformBar.frame(maxWidth:.infinity)
   if entry.layout == "grid"{
    HStack(alignment:.top,spacing:8){
     ForEach(Array(entry.tracks.dropFirst(min(entry.queueIndex,max(entry.tracks.count-6,0))).prefix(6))){t in
      Link(destination:dailyTrackURL(provider:entry.selectedID,trackID:t.id,tapAction:entry.tapAction)){
       VStack(spacing:4){
        DailyCoverView(cover:t.cover,corner:8).aspectRatio(1,contentMode:.fit).frame(maxWidth:.infinity)
        Text(t.name).font(.system(size:10)).foregroundColor(fg).lineLimit(1)
       }
      }
     }
    }
   }else{
    VStack(spacing:5){
     ForEach(Array(entry.tracks.enumerated().dropFirst(min(entry.queueIndex,max(entry.tracks.count-(entry.layout=="list3" ? 3 : entry.layout=="list5" ? 5 : 4),0))).prefix(entry.layout=="list3" ? 3 : entry.layout=="list5" ? 5 : 4)),id:\.offset){pair in
      let t=pair.element; let isCurrent=pair.offset == entry.queueIndex
      Link(destination:dailyTrackURL(provider:entry.selectedID,trackID:t.id,tapAction:entry.tapAction)){
       HStack(spacing:10){
        DailyCoverView(cover:t.cover,corner:6).frame(width:32,height:32)
        VStack(alignment:.leading,spacing:2){
         Text(t.name).font(.system(size:13,weight:isCurrent ? .bold : .medium)).foregroundColor(isCurrent ? Color.accentColor : fg).lineLimit(1)
         Text(t.artist).font(.system(size:11)).foregroundColor(.secondary).lineLimit(1)
        }
        Spacer(minLength:0)
        Image(systemName:isCurrent && entry.playing ? "pause.fill" : "play.fill").font(.system(size:11)).foregroundColor(isCurrent ? Color.accentColor : .secondary)
       }
      }
     }
    }
   }
   Spacer(minLength:0)
  }
 }
}

struct CodaDailyWidget:Widget{
 var body:some WidgetConfiguration{
  StaticConfiguration(kind:"CodaDailyWidget",provider:DailyProvider()){entry in
   DailyWidgetView(entry:entry)
  }.configurationDisplayName("Coda 每日推荐").description("各平台每日推荐，箭头切换平台，点按播放")
   .supportedFamilies([.systemSmall,.systemMedium])
   .contentMarginsDisabled()
 }
}
