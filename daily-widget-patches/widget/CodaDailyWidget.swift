import WidgetKit
import SwiftUI
import AppIntents

// 每日推荐小组件 (kind CodaDailyWidget), 与播放小组件同属一个 appex target.
//
// 复用 CodaWidget.swift 的同模块全局, 本文件不要重定义:
//   groupID / groupSource  -- App Group 自适应解析 (ALTAppGroups ->
//      embedded.mobileprovision -> 硬编码 fallback), 原样保留.
//      注意: 不要在这里硬编码契约里的 group.wow.caicai.coda; 换证书/
//      SideStore 时实际组 id 会变, 导出器与本文件都必须走解析结果,
//      否则读不到 daily-widget.json.
//   wlog(_:)               -- 共享容器 bridge-log.txt, 受 widgetLogEnabled 开关.
//   AdaptiveBG             -- iOS 17 containerBackground 封装.
//   Image.accentedFullColor() -- iOS 18 accented 渲染保全彩封面.
// 部署目标 iOS 17.0 (project.pbxproj), 故 Button(intent:) / Link /
// containerBackground / AppIntent @Parameter 均可直接用, 无需 #available.
//
// 数据契约 (主 App 导出器写, 本文件只读):
//   共享容器 daily-widget.json:
//     {date:"yyyy-MM-dd", platforms:[{id,name,tracks:[{id,name,artist,coverFile}]}]}
//   封面: 共享容器 daily-covers/<coverFile> (coverFile 也可自带相对路径).
//   共享组 UserDefaults:
//     dailyWidget.defaultProvider  String   默认平台
//     dailyWidget.hiddenProviders  [String] 隐藏平台
//     dailyWidget.layout           "list" / "grid"
//     dailyWidget.tapAction        "play" / "open"
//     dailyWidget.selectedProvider String   切换按钮写入 (本文件写)
//
// 平台完全动态: 只按 daily-widget.json 的 platforms 数组渲染 (主 App
// 只导出已安装/已登录/有推荐能力的平台), 平台名用 JSON 的 name,
// 本文件不写死任何平台 id/名称/图标/颜色映射; 选中态只用系统
// accentColor, 无封面只用通用 music.note, 任何新平台都有兜底样式.
// 平台多时中号按钮排开窗显示 (见 barPlatforms), 小号靠"切下一个"轮转.
//
// 交互路线 (真机死路别重蹈, 见 CodaWidget.swift bridge24-26 注释):
//   切平台 = AppIntent 只写 UserDefaults + reloadTimelines, 不打开 App;
//   点歌   = 系统 Link coda-widget://daily?... , 由系统前台宿主 App 并
//            回调其 openURL 处理. 不要在 intent 里 continueInForeground
//            或 extension 内 open URL scheme (Code=2018 / appFound=false).

// MARK: - 数据模型

// id 容错: 契约未写明类型, 导出器写 String 或 Int 都能解, 避免整文件解码失败.
struct DailyFlexID:Decodable{
 let value:String
 init(from decoder:Decoder)throws{
  let c=try decoder.singleValueContainer()
  if let s=try? c.decode(String.self){ value=s }
  else if let i=try? c.decode(Int.self){ value=String(i) }
  else if let d=try? c.decode(Double.self){ value=d == d.rounded() ? String(Int(d)) : String(d) }
  else{ value="" }
 }
}
struct DailyFileTrack:Decodable{
 let id:DailyFlexID; let name:String; let artist:String; let coverFile:String?
 enum CodingKeys:String,CodingKey{case id,name,artist,coverFile}
 init(from decoder:Decoder)throws{
  let c=try decoder.container(keyedBy:CodingKeys.self)
  id=(try? c.decode(DailyFlexID.self,forKey:.id)) ?? DailyFlexID(value:"")
  name=(try? c.decode(String.self,forKey:.name)) ?? ""
  artist=(try? c.decode(String.self,forKey:.artist)) ?? ""
  coverFile=try? c.decodeIfPresent(String.self,forKey:.coverFile)
 }
}
extension DailyFlexID{init(value:String){self.value=value}}
struct DailyFilePlatform:Decodable{
 let id:DailyFlexID; let name:String; let tracks:[DailyFileTrack]
 enum CodingKeys:String,CodingKey{case id,name,tracks}
 init(from decoder:Decoder)throws{
  let c=try decoder.container(keyedBy:CodingKeys.self)
  id=(try? c.decode(DailyFlexID.self,forKey:.id)) ?? DailyFlexID(value:"")
  name=(try? c.decode(String.self,forKey:.name)) ?? ""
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

// MARK: - Entry

struct DailyTrackItem:Identifiable{
 let id:String; let name:String; let artist:String; let cover:UIImage?
}
struct DailyPlatformItem:Identifiable{
 let id:String; let name:String
}
struct DailyEntry:TimelineEntry{
 let date:Date
 var relevance:TimelineEntryRelevance?{TimelineEntryRelevance(score:90)}
 let hasData:Bool        // daily-widget.json 存在且至少一个可见平台
 let fileDate:String     // 文件里的 date, 无数据时为 ""
 let isStale:Bool        // fileDate 不是今天
 let platforms:[DailyPlatformItem]  // 过滤 hiddenProviders 后的可见平台
 let selectedID:String
 let selectedName:String
 let nextProviderID:String?  // 小号"切下一个"目标, 仅一个平台时 nil
 let tracks:[DailyTrackItem] // 选中平台的歌 (最多 6 首, 列表取前 3)
 let layout:String       // "list" / "grid"
 let tapAction:String    // "play" / "open"
}

// MARK: - 切平台 Intent

// 只写 selectedProvider 并刷新本 kind 的 timeline, 不打开 App.
// openAppWhenRun 保持 false (默认值, 显式写出防误改).
struct SwitchPlatformIntent:AppIntent{
 static var title:LocalizedStringResource="切换每日推荐平台"
 static var isDiscoverable=false
 static var openAppWhenRun:Bool=false
 @Parameter(title:"平台") var providerID:String
 init(){ providerID="" }
 init(providerID:String){ self.providerID=providerID }
 func perform()async throws->some IntentResult{
  let d=UserDefaults(suiteName:groupID)
  if !providerID.isEmpty{
   d?.set(providerID,forKey:"dailyWidget.selectedProvider")
   d?.synchronize()
  }
  wlog("daily switch provider=\(providerID) group=\(groupID) groupSrc=\(groupSource)")
  WidgetCenter.shared.reloadTimelines(ofKind:"CodaDailyWidget")
  return .result()
 }
}

// MARK: - Provider

var lastDailyLog=""
struct DailyProvider:TimelineProvider{
 func todayString(_ date:Date)->String{
  let f=DateFormatter()
  f.calendar=Calendar(identifier:.gregorian)
  f.locale=Locale(identifier:"en_US_POSIX")
  f.timeZone=TimeZone.current
  f.dateFormat="yyyy-MM-dd"
  return f.string(from:date)
 }
 // 封面: 共享容器 daily-covers/<coverFile>; coverFile 自带 "/" 时按
 // 相对共享容器的路径读. 下采样同播放小组件 (240px), 防渲染进程
 // 归档大图; 6 张封面约 1.4MB, 在 widget 内存限内.
 func loadCover(_ coverFile:String?)->UIImage?{
  guard let coverFile=coverFile,!coverFile.isEmpty,
        let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID)
  else{ return nil }
  let rel=coverFile.hasPrefix("/") ? String(coverFile.dropFirst()) : coverFile
  let url=rel.contains("/") ? dir.appendingPathComponent(rel)
                            : dir.appendingPathComponent("daily-covers").appendingPathComponent(rel)
  guard let data=try? Data(contentsOf:url),let raw=UIImage(data:data) else{ return nil }
  let maxPx:CGFloat=240; let px=max(raw.size.width,raw.size.height)*raw.scale
  if px>maxPx{ let sc=maxPx/px; let sz=CGSize(width:raw.size.width*sc,height:raw.size.height*sc)
   return UIGraphicsImageRenderer(size:sz).image{_ in raw.draw(in:CGRect(origin:.zero,size:sz))}
  }
  return raw
 }
 func emptyEntry(_ date:Date,layout:String,tapAction:String)->DailyEntry{
  DailyEntry(date:date,hasData:false,fileDate:"",isStale:false,platforms:[],
             selectedID:"",selectedName:"",nextProviderID:nil,tracks:[],
             layout:layout,tapAction:tapAction)
 }
 func load(_ date:Date)->DailyEntry{
  let d=UserDefaults(suiteName:groupID)
  let rawLayout=d?.string(forKey:"dailyWidget.layout") ?? "list4"
  let layout=["list3","list4","list5","grid"].contains(rawLayout) ? rawLayout : "list4"
  let tapAction=(d?.string(forKey:"dailyWidget.tapAction") == "open") ? "open" : "play"
  let hidden=Set(d?.stringArray(forKey:"dailyWidget.hiddenProviders") ?? [])
  guard let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID),
        let data=try? Data(contentsOf:dir.appendingPathComponent("daily-widget.json")),
        let file=try? JSONDecoder().decode(DailyFile.self,from:data)
  else{
   let key="nodata|\(layout)|\(tapAction)"
   if key != lastDailyLog{ lastDailyLog=key; wlog("daily provider nodata group=\(groupID) groupSrc=\(groupSource) container=\(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID) != nil)") }
   return emptyEntry(date,layout:layout,tapAction:tapAction)
  }
  let visible=file.platforms.filter{!hidden.contains($0.id.value)}
  guard !visible.isEmpty else{
   let key="allhidden|\(file.date)"
   if key != lastDailyLog{ lastDailyLog=key; wlog("daily provider all-hidden date=\(file.date) platforms=\(file.platforms.count) hidden=\(hidden.count)") }
   return DailyEntry(date:date,hasData:false,fileDate:file.date,isStale:file.date != todayString(date),
                     platforms:[],selectedID:"",selectedName:"",nextProviderID:nil,tracks:[],
                     layout:layout,tapAction:tapAction)
  }
  // 选中: selectedProvider -> defaultProvider -> 第一个可见平台.
  // 写了但已被隐藏/不存在的 id 自动落到下一级, 不显示空白.
  let wanted=[d?.string(forKey:"dailyWidget.selectedProvider"),
              d?.string(forKey:"dailyWidget.defaultProvider")].compactMap{$0}
  var selected=visible[0]
  for w in wanted{
   if let hit=visible.first(where:{$0.id.value == w}){ selected=hit; break }
  }
  let selIdx=visible.firstIndex(where:{$0.id.value == selected.id.value}) ?? 0
  let nextID=visible.count>1 ? visible[(selIdx+1)%visible.count].id.value : nil
  let tracks=selected.tracks.prefix(6).map{
   DailyTrackItem(id:$0.id.value,name:$0.name,artist:$0.artist,cover:loadCover($0.coverFile))
  }
  let stale=file.date != todayString(date)
  let key="\(file.date)|\(selected.id.value)|\(visible.count)|\(tracks.count)|\(layout)|\(tapAction)|\(stale)"
  if key != lastDailyLog{ lastDailyLog=key; wlog("daily provider date=\(file.date) stale=\(stale) selected=\(selected.id.value) visible=\(visible.map{$0.id.value}.joined(separator:",")) tracks=\(tracks.count) covers=\(tracks.filter{$0.cover != nil}.count) layout=\(layout) tap=\(tapAction) group=\(groupID) groupSrc=\(groupSource)") }
  return DailyEntry(date:date,hasData:true,fileDate:file.date,isStale:stale,
                    platforms:visible.map{DailyPlatformItem(id:$0.id.value,name:$0.name)},
                    selectedID:selected.id.value,selectedName:selected.name,
                    nextProviderID:nextID,tracks:tracks,layout:layout,tapAction:tapAction)
 }
 func placeholder(in context:Context)->DailyEntry{
  // 占位不读盘 (同播放小组件 placeholder 风格), 给画廊一个像样的样子.
  DailyEntry(date:Date(),hasData:true,fileDate:"",isStale:false,
             platforms:[DailyPlatformItem(id:"",name:"每日推荐")],
             selectedID:"",selectedName:"每日推荐",nextProviderID:nil,
             tracks:(0..<3).map{DailyTrackItem(id:"\($0)",name:"每日推荐歌曲",artist:"Coda",cover:nil)},
             layout:"list4",tapAction:"play")
 }
 func getSnapshot(in context:Context,completion:@escaping(DailyEntry)->Void){
  completion(load(Date()))
 }
 func getTimeline(in context:Context,completion:@escaping(Timeline<DailyEntry>)->Void){
  // 次日凌晨刷新 + 每小时兜底: policy 取 min(次日 00:05, 现在+1h).
  // 另预排一个次日 00:01 的过期标注 entry (同播放小组件预排过期帧的
  // 做法): 即使 provider 没被唤醒, 跨天后也会自己标上日期, 不会把
  // 昨天的推荐冒充今天. 无数据/已过期时只靠每小时兜底重试读文件
  // (导出器写完文件后主 App 侧应 reloadTimelines, 那才是即时路径).
  let now=Date(); let e=load(now)
  let cal=Calendar.current
  let tomorrow=cal.date(byAdding:.day,value:1,to:cal.startOfDay(for:now)) ?? now.addingTimeInterval(86400)
  let midnight=tomorrow.addingTimeInterval(60)       // 00:01 标过期
  let policyDate=min(tomorrow.addingTimeInterval(300),now.addingTimeInterval(3600)) // 00:05 / +1h
  if e.hasData && !e.isStale{
   let staleEntry=DailyEntry(date:midnight,hasData:e.hasData,fileDate:e.fileDate,isStale:true,
                             platforms:e.platforms,selectedID:e.selectedID,selectedName:e.selectedName,
                             nextProviderID:e.nextProviderID,tracks:e.tracks,
                             layout:e.layout,tapAction:e.tapAction)
   wlog("daily timeline entries=2 staleAt=\(midnight.timeIntervalSince1970) policy=\(policyDate.timeIntervalSince1970) family=\(context.family)")
   completion(Timeline(entries:[e,staleEntry],policy:.after(policyDate)))
  }else{
   wlog("daily timeline entries=1 hasData=\(e.hasData) stale=\(e.isStale) policy=\(policyDate.timeIntervalSince1970) family=\(context.family)")
   completion(Timeline(entries:[e],policy:.after(policyDate)))
  }
 }
}

// MARK: - View

// 点歌 Link: coda-widget://daily?provider=<id>&id=<trackId>[&action=open]
// tapAction=play 时不带 action (宿主默认播放), open 时带 action=open
// (宿主只打开对应页面不播放). URLComponents 负责百分号编码 id.
func dailyTrackURL(provider:String,trackID:String,tapAction:String)->URL{
 var c=URLComponents()
 c.scheme="coda-widget"; c.host="daily"
 var q=[URLQueryItem(name:"provider",value:provider),
        URLQueryItem(name:"id",value:trackID)]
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
    .fill(Color.secondary.opacity(0.18))
    .overlay(Image(systemName:"music.note").foregroundColor(.secondary))
  }
 }
}

struct DailyWidgetView:View{
 var entry:DailyEntry
 @Environment(\.widgetFamily) var family
 @Environment(\.colorScheme) var scheme
 var bg:Color{scheme == .dark ? .black : .white}
 var fg:Color{scheme == .dark ? .white : .black}

 // 过期标注: "12-19" 形式短日期, 解析不出就原样显示 fileDate.
 var staleLabel:String{
  let parts=entry.fileDate.split(separator:"-")
  return parts.count == 3 ? "\(parts[1])-\(parts[2])" : entry.fileDate
 }
 @ViewBuilder var staleBadge:some View{
  if entry.isStale && !entry.fileDate.isEmpty{
   Text("非今日 · \(staleLabel)")
    .font(.system(size:10,weight:.medium))
    .foregroundColor(.orange)
    .lineLimit(1)
    .fixedSize(horizontal:true,vertical:false)
  }
 }

 var body:some View{
  Group{
   if !entry.hasData{ emptyView }
   else if family == .systemMedium{ mediumView }
   else{ smallView }
  }
  .frame(maxWidth:.infinity,maxHeight:.infinity)
  .padding(12)
  .modifier(AdaptiveBG(bg:bg))
  // 空白处点按打开 Coda (交互按钮/歌曲 Link 区域优先, 不受此影响).
  .widgetURL(URL(string:"coda-widget://open")!)
 }

 // 无数据: 文件不存在/解码失败/平台全被隐藏. 点按打开 Coda 生成.
 var emptyView:some View{
  VStack(spacing:6){
   Image(systemName:"calendar.badge.clock").font(.system(size:28)).foregroundColor(.secondary)
   Text("暂无每日推荐").font(.system(size:14,weight:.semibold)).foregroundColor(fg)
   Text(entry.fileDate.isEmpty ? "打开 Coda 生成今日推荐" : "数据日期 \(entry.fileDate), 打开 Coda 刷新")
    .font(.system(size:11)).foregroundColor(.secondary).lineLimit(2).multilineTextAlignment(.center)
  }.padding(8)
 }

 // 中号平台按钮排的显示窗口: 平台数完全由 JSON 决定 (可能十几家),
 // 小组件不能横向滚动, 全挤一排名字会读不了. <=6 家全显示; >6 家
 // 显示以选中平台为中心的 5 家窗口, 尾部加"切下一个"按钮轮转,
 // 窗口随选中平台移动, 所有平台都够得着. 不写死任何平台.
 var barPlatforms:[DailyPlatformItem]{
  let all=entry.platforms
  if all.count<=6{ return all }
  let sel=all.firstIndex(where:{$0.id == entry.selectedID}) ?? 0
  let start=min(max(sel-2,0),all.count-5)
  return Array(all[start..<(start+5)])
 }

 // 中号: 顶部平台按钮排 + 列表(3 首)/封面格(6 首).
 var mediumView:some View{
  VStack(alignment:.leading,spacing:8){
   HStack(spacing:6){
    ForEach(barPlatforms){p in
     Button(intent:SwitchPlatformIntent(providerID:p.id)){
      Text(p.name)
       .font(.system(size:entry.platforms.count>4 ? 11 : 12,weight:p.id == entry.selectedID ? .semibold : .regular))
       .lineLimit(1).minimumScaleFactor(0.6)
       .foregroundColor(p.id == entry.selectedID ? .white : fg)
       .padding(.horizontal,6).padding(.vertical,4)
       .frame(maxWidth:.infinity)
       .background(Capsule().fill(p.id == entry.selectedID ? Color.accentColor : Color.secondary.opacity(0.16)))
     }.buttonStyle(.plain)
    }
    if entry.platforms.count>6,let next=entry.nextProviderID{
     Button(intent:SwitchPlatformIntent(providerID:next)){
      Image(systemName:"chevron.right")
       .font(.system(size:11,weight:.semibold)).foregroundColor(.accentColor)
       .frame(width:24,height:22)
       .background(Capsule().fill(Color.secondary.opacity(0.16)))
     }.buttonStyle(.plain)
    }
    staleBadge
   }
   if entry.tracks.isEmpty{
    Spacer()
    Text("该平台暂无推荐").font(.system(size:13)).foregroundColor(.secondary)
     .frame(maxWidth:.infinity)
    Spacer()
   }else if entry.layout == "grid"{
    Spacer(minLength:0)
    HStack(alignment:.top,spacing:8){
     ForEach(entry.tracks){t in
      Link(destination:dailyTrackURL(provider:entry.selectedID,trackID:t.id,tapAction:entry.tapAction)){
       VStack(spacing:4){
        DailyCoverView(cover:t.cover,corner:8)
         .aspectRatio(1,contentMode:.fit)
         .frame(maxWidth:.infinity)
        Text(t.name).font(.system(size:10)).foregroundColor(fg).lineLimit(1)
       }
      }
     }
    }
    Spacer(minLength:0)
   }else{
    VStack(spacing:5){
     ForEach(Array(entry.tracks.prefix(entry.layout=="list3" ? 3 : entry.layout=="list5" ? 5 : 4))){t in
      Link(destination:dailyTrackURL(provider:entry.selectedID,trackID:t.id,tapAction:entry.tapAction)){
       HStack(spacing:10){
        DailyCoverView(cover:t.cover,corner:6).frame(width:32,height:32)
        VStack(alignment:.leading,spacing:2){
         Text(t.name).font(.system(size:13,weight:.medium)).foregroundColor(fg).lineLimit(1)
         Text(t.artist).font(.system(size:11)).foregroundColor(.secondary).lineLimit(1)
        }
        Spacer(minLength:0)
        Image(systemName:entry.tapAction == "open" ? "arrow.up.right" : "play.fill")
         .font(.system(size:11)).foregroundColor(.secondary)
       }
      }
     }
    }
    Spacer(minLength:0)
   }
  }
 }

 // 小号: 平台名 + 切下一个按钮 + 第一首封面/歌名/歌手.
 var smallView:some View{
  VStack(alignment:.leading,spacing:6){
   HStack(spacing:4){
    Text(entry.selectedName)
     .font(.system(size:13,weight:.semibold)).foregroundColor(fg).lineLimit(1)
    Spacer(minLength:0)
    staleBadge
    if let next=entry.nextProviderID{
     Button(intent:SwitchPlatformIntent(providerID:next)){
      Image(systemName:"arrow.triangle.2.circlepath")
       .font(.system(size:13,weight:.medium)).foregroundColor(.accentColor)
       .frame(width:28,height:22)
       .background(Capsule().fill(Color.secondary.opacity(0.16)))
     }.buttonStyle(.plain)
    }
   }
   if let t=entry.tracks.first{
    Link(destination:dailyTrackURL(provider:entry.selectedID,trackID:t.id,tapAction:entry.tapAction)){
     VStack(alignment:.leading,spacing:4){
      DailyCoverView(cover:t.cover,corner:10)
       .frame(maxWidth:.infinity,maxHeight:.infinity)
      Text(t.name).font(.system(size:13,weight:.medium)).foregroundColor(fg).lineLimit(1)
      Text(t.artist).font(.system(size:11)).foregroundColor(.secondary).lineLimit(1)
     }
    }
   }else{
    Spacer()
    Text("该平台暂无推荐").font(.system(size:12)).foregroundColor(.secondary)
    Spacer()
   }
  }
 }
}

struct CodaDailyWidget:Widget{
 var body:some WidgetConfiguration{
  StaticConfiguration(kind:"CodaDailyWidget",provider:DailyProvider()){entry in
   DailyWidgetView(entry:entry)
  }.configurationDisplayName("Coda 每日推荐").description("各平台每日推荐, 点按播放")
   .supportedFamilies([.systemSmall,.systemMedium])
   .contentMarginsDisabled()
  // 关系统边距改手动 padding(12): 中号高 158, 系统边距下
  // 平台排 + 3 行列表塞不进, 手动边距才能算准高度.
 }
}
