import AppKit
import SwiftUI
import CoreGraphics
import ServiceManagement
import Darwin

enum AppLanguage:String,CaseIterable,Identifiable {
    case italian="it", english="en"
    var id:String { rawValue }
    var name:String { self == .italian ? "Italiano" : "English" }
}
enum L {
    static let preferenceKey="appInterfaceLanguage"
    static var language:AppLanguage {
        if CommandLine.arguments.contains("--render-preview") ||
            CommandLine.arguments.contains("--render-dashboard-preview") { return .english }
        return AppLanguage(rawValue:UserDefaults.standard.string(forKey:preferenceKey) ?? "it") ?? .italian
    }
    static let englishBundle:Bundle? = Bundle.main.path(forResource:"en",ofType:"lproj").flatMap{Bundle(path:$0)}
    static func t(_ italian:String,language:AppLanguage?=nil)->String {
        guard (language ?? self.language) == .english else { return italian }
        return englishBundle?.localizedString(forKey:italian,value:italian,table:"Localizable") ?? italian
    }
    static func format(_ italian:String,_ number:Int32)->String { String(format:t(italian),number) }
    static func active(_ count:Int)->String { format(count==1 ? "%d attivo" : "%d attivi",Int32(count)) }
    static func off(_ count:Int)->String { format(count==1 ? "%d spento" : "%d spenti",Int32(count)) }
    static func countdown(_ count:Int)->String {
        count==1 ? t("Ripristino automatico tra 1 secondo.") : format("Ripristino automatico tra %d secondi.",Int32(count))
    }
}

struct Monitor: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var builtIn: Bool
    var displayName:String {
        guard builtIn else { return name }
        return name.localizedCaseInsensitiveContains("retina") ? L.t("Monitor Retina integrato") : L.t("Schermo integrato")
    }
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}
struct Preset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var monitors: [Monitor]
    var primary: String
    // Optional for compatibility with the original 0.1.x presets.
    var inactive: [Monitor]? = nil
    var inactiveIDs: Set<String> { Set((inactive ?? []).map(\.id)) }
    var allMonitors:[Monitor] { (monitors + (inactive ?? [])).sorted {
        $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending
    } }
    // Editing changes only this value, never macOS or the power controller.
    mutating func setMonitor(_ id:String, enabled:Bool) {
        if enabled {
            guard let m=inactive?.first(where:{$0.id==id}) else { return }
            inactive?.removeAll(where:{$0.id==id})
            monitors.append(m)
            if !valid {
                // Place it next to the rightmost active screen if its old position is unavailable.
                let anchor=monitors.filter{$0.id != id}.max { $0.x+$0.w < $1.x+$1.w }
                if let anchor,let index=monitors.firstIndex(where:{$0.id==id}) {
                    monitors[index].x=anchor.x+anchor.w; monitors[index].y=anchor.y
                }
            }
        } else {
            guard monitors.count>1,let m=monitors.first(where:{$0.id==id}) else { return }
            monitors.removeAll(where:{$0.id==id})
            inactive=(inactive ?? [])+[m]
            if primary==id {
                primary=monitors.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }.first!.id
            }
        }
        // Removing a central display can produce an island. Keep the remaining
        // screens contiguous so the draft is immediately usable.
        if !valid {
            var x=0
            monitors=monitors.sorted{$0.x == $1.x ? $0.y < $1.y : $0.x < $1.x}.map {
                var m=$0; m.x=x; m.y=0; x += m.w; return m
            }
        }
        self=normalized
    }
    // macOS may choose a new logical resolution when a monitor is disabled.
    // Keep the relative edge relationships using the actual size; do not change modes.
    func fitted(to current:Preset) -> Preset {
        guard Set(monitors.map(\.id))==Set(current.monitors.map(\.id)),
              !compatible(current), !inactiveIDs.isEmpty else { return normalized }
        let source=normalized
        var output=source
        for i in output.monitors.indices {
            if let actual=current.monitors.first(where:{$0.id==output.monitors[i].id}) {
                output.monitors[i].w=actual.w; output.monitors[i].h=actual.h
            }
        }
        var placed:Set<String>=[primary]
        while placed.count<output.monitors.count {
            var progressed=false
            for a in source.monitors where placed.contains(a.id) {
                guard let anchor=output.monitors.first(where:{$0.id==a.id}) else { continue }
                for b in source.monitors where !placed.contains(b.id) {
                    guard let i=output.monitors.firstIndex(where:{$0.id==b.id}) else { continue }
                    var n=output.monitors[i]
                    if (a.x+a.w==b.x || b.x+b.w==a.x) && max(a.y,b.y)<min(a.y+a.h,b.y+b.h) {
                        n.x=a.x+a.w==b.x ? anchor.x+anchor.w : anchor.x-n.w
                        let dy=Int(Double(b.y-a.y)*Double(anchor.h)/Double(a.h))
                        n.y=anchor.y+min(max(dy,1-n.h),anchor.h-1)
                    } else if (a.y+a.h==b.y || b.y+b.h==a.y) && max(a.x,b.x)<min(a.x+a.w,b.x+b.w) {
                        n.y=a.y+a.h==b.y ? anchor.y+anchor.h : anchor.y-n.h
                        let dx=Int(Double(b.x-a.x)*Double(anchor.w)/Double(a.w))
                        n.x=anchor.x+min(max(dx,1-n.w),anchor.w-1)
                    } else { continue }
                    output.monitors[i]=n; placed.insert(b.id); progressed=true
                }
            }
            if !progressed { break }
        }
        if placed.count != output.monitors.count || !output.valid {
            var x=0
            output.monitors=output.monitors.sorted{$0.x == $1.x ? $0.y < $1.y : $0.x < $1.x}.map {
                var m=$0; m.x=x; m.y=0; x += m.w; return m
            }
        }
        return output.normalized
    }
    func matchesActual(_ actual:Preset)->Bool {
        // A physically absent screen requested OFF is already in its desired state.
        // Compare only the active layout; unrelated inactive screens are untouched.
        var expected=fitted(to:actual)
        var live=actual
        expected.inactive=nil; live.inactive=nil
        return expected.sameLayout(live)
    }
    var normalized: Preset {
        guard let main = monitors.first(where: {$0.id == primary}) else { return self }
        var copy = self
        for i in copy.monitors.indices { copy.monitors[i].x -= main.x; copy.monitors[i].y -= main.y }
        if let off=copy.inactive {
            copy.inactive=off.map { var m=$0; m.x -= main.x; m.y -= main.y; return m }
        }
        return copy
    }
    var valid: Bool {
        guard !monitors.isEmpty, allMonitors.count <= 32, Set(allMonitors.map(\.id)).count == allMonitors.count,
              monitors.contains(where: {$0.id == primary}),
              monitors.allSatisfy({$0.w > 0 && $0.h > 0 && abs(Double($0.x)) < 100000 && abs(Double($0.y)) < 100000}) else { return false }
        for i in monitors.indices {
            for j in monitors.indices where i < j {
                let r = monitors[i].rect.intersection(monitors[j].rect)
                if !r.isNull && r.width > 0 && r.height > 0 { return false }
            }
        }
        var seen: Set<String> = [primary]
        var changed = true
        while changed {
            changed = false
            for a in monitors where seen.contains(a.id) {
                for b in monitors where !seen.contains(b.id) {
                    let horizontal = (a.x + a.w == b.x || b.x + b.w == a.x) && max(a.y,b.y) < min(a.y+a.h,b.y+b.h)
                    let vertical = (a.y+a.h == b.y || b.y+b.h == a.y) && max(a.x,b.x) < min(a.x+a.w,b.x+b.w)
                    if horizontal || vertical { seen.insert(b.id); changed = true }
                }
            }
        }
        return seen.count == monitors.count
    }
    func compatible(_ other: Preset) -> Bool {
        Set(monitors.map(\.id)) == Set(other.monitors.map(\.id)) &&
        monitors.allSatisfy { m in other.monitors.contains { $0.id == m.id && $0.w == m.w && $0.h == m.h } }
    }
    func sameLayout(_ other: Preset) -> Bool {
        let a = normalized, b = other.normalized
        return a.primary == b.primary && a.inactiveIDs == b.inactiveIDs && a.compatible(b) && a.monitors.allSatisfy { m in b.monitors.contains { $0.id == m.id && $0.x == m.x && $0.y == m.y } }
    }
}
enum DisplayFailure: LocalizedError {
    case unavailable, mirror, mismatch, invalid, core(Int32), verification, powerUnavailable, lastDisplay, powerVerify
    var errorDescription: String? {
        switch self {
        case .powerUnavailable: return L.t("Il controllo di questo schermo non è disponibile su questa versione di macOS.")
        case .lastDisplay: return L.t("Deve rimanere attivo almeno uno schermo utilizzabile.")
        case .powerVerify: return L.t("Non è stato possibile verificare lo stato dello schermo. Ripristino tentato; usa Riattiva tutti gli schermi o ricollega il monitor.")
        case .unavailable: return L.t("Nessuno schermo rilevato. Collega i monitor e riprova.")
        case .mirror: return L.t("Disattiva la duplicazione degli schermi prima di usare i preset.")
        case .mismatch: return L.t("Gli schermi collegati o le loro risoluzioni non corrispondono al preset.")
        case .invalid: return L.t("Gli schermi devono toccarsi senza sovrapporsi.")
        case .core(let code): return L.format("macOS non ha accettato la disposizione (errore %d).",Int32(code))
        case .verification: return L.t("macOS ha modificato la disposizione richiesta. È stato tentato il ripristino.")
        }
    }
}
enum DisplayEngine {
    static func snapshot() throws -> (Preset, [String: CGDirectDisplayID]) {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0, count <= 32 else { throw DisplayFailure.unavailable }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { throw DisplayFailure.unavailable }
        var monitors: [Monitor] = []
        var mapping: [String: CGDirectDisplayID] = [:]
        var primary = ""
        for id in ids.prefix(Int(count)) {
            if CGDisplayIsInMirrorSet(id) != 0 { throw DisplayFailure.mirror }
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                  let str = CFUUIDCreateString(nil, uuid) else { throw DisplayFailure.unavailable }
            let key = str as String
            guard mapping[key] == nil else { throw DisplayFailure.unavailable }
            let r = CGDisplayBounds(id)
            let builtIn = CGDisplayIsBuiltin(id) != 0
            let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
            let localized = screen?.localizedName.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            let name = localized.isEmpty ? (builtIn ? "MacBook" : L.format("Monitor %d",Int32(monitors.count+1))) : localized
            monitors.append(Monitor(id:key,name:name,x:Int(r.origin.x),y:Int(r.origin.y),w:Int(r.width),h:Int(r.height),builtIn:builtIn))
            mapping[key] = id
            if CGDisplayIsMain(id) != 0 { primary = key }
        }
        guard !primary.isEmpty else { throw DisplayFailure.unavailable }
        return (Preset(name:L.t("Disposizione attuale"), monitors:monitors, primary:primary).normalized, mapping)
    }
    static func configure(_ preset: Preset, option: CGConfigureOption) throws {
        let (current, map) = try snapshot()
        let p = preset.normalized
        guard p.compatible(current) else { throw DisplayFailure.mismatch }
        guard p.valid else { throw DisplayFailure.invalid }
        var config: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&config)
        guard begin == .success, let config else { throw DisplayFailure.core(begin.rawValue) }
        let ordered = p.monitors.filter{$0.id != p.primary} + p.monitors.filter{$0.id == p.primary}
        for m in ordered {
            guard let id = map[m.id] else { CGCancelDisplayConfiguration(config); throw DisplayFailure.mismatch }
            let result = CGConfigureDisplayOrigin(config, id, Int32(m.x), Int32(m.y))
            if result != .success { CGCancelDisplayConfiguration(config); throw DisplayFailure.core(result.rawValue) }
        }
        let result = CGCompleteDisplayConfiguration(config, option)
        guard result == .success else { throw DisplayFailure.core(result.rawValue) }
    }
}
// SkyLight is private; never require it for the original layout-only features.
enum DisplayPower {
    typealias List = @convention(c) (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>) -> CGError
    typealias Toggle = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, Bool) -> CGError
    static let framework = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    static let list: List? = symbol("SLSGetDisplayList", List.self)
    static let toggle: Toggle? = symbol("SLSConfigureDisplayEnabled", Toggle.self)
    static func symbol<T>(_ name:String, _ type:T.Type) -> T? {
        guard let pointer = dlsym(framework, name) ?? dlsym(nil,name) else { return nil }
        return unsafeBitCast(pointer,to:type)
    }
    static func uuid(_ id:CGDirectDisplayID) -> String? {
        guard let u=CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let value=CFUUIDCreateString(nil,u) else { return nil }
        return value as String
    }
    static func all() -> [String:CGDirectDisplayID] {
        guard let list else { return [:] }
        var count:UInt32=0
        guard list(0,nil,&count) == .success, count>0, count<=64 else { return [:] }
        var ids=[CGDirectDisplayID](repeating:0,count:Int(count))
        guard list(count,&ids,&count) == .success, count<=ids.count else { return [:] }
        var result:[String:CGDirectDisplayID]=[:]
        for id in ids.prefix(Int(count)) where id != 0 {
            if let key=uuid(id), result[key]==nil { result[key]=id }
        }
        return result
    }
    struct RecoveryID:Codable { var id:CGDirectDisplayID; var boot:String }
    // A separate atomic file avoids nil UserDefaults suite initialization
    // and is shared by the GUI and recovery CLI in the same login session.
    static var recoveryURL:URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Display Presets/display-recovery.json")
    }
    static let bootSession:String = {
        var length=0
        guard sysctlbyname("kern.bootsessionuuid",nil,&length,nil,0)==0,length>1,length<128 else { return "" }
        var buffer=[CChar](repeating:0,count:length)
        guard sysctlbyname("kern.bootsessionuuid",&buffer,&length,nil,0)==0 else { return "" }
        return String(cString:buffer)
    }()
    static func recoveryIDs(at url:URL?=nil)->[String:RecoveryID] {
        (try? JSONDecoder().decode([String:RecoveryID].self,from:Data(contentsOf:url ?? recoveryURL))) ?? [:]
    }
    static func cache(_ key:String,_ id:CGDirectDisplayID,at url:URL?=nil,boot:String?=nil) throws {
        let session=boot ?? bootSession
        guard !session.isEmpty else { throw DisplayFailure.powerUnavailable }
        let target=url ?? recoveryURL
        var records=recoveryIDs(at:target); records[key]=RecoveryID(id:id,boot:session)
        try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(records).write(to:target,options:.atomic)
        let saved=recoveryIDs(at:target)[key]
        guard saved?.id==id && saved?.boot==session else { throw DisplayFailure.powerUnavailable }
    }
    static func acceptableFallback(_ id:CGDirectDisplayID, key:String, known:[String:CGDirectDisplayID], active:[String:CGDirectDisplayID], currentBoot:String, recordedBoot:String) -> Bool {
        id != 0 && !currentBoot.isEmpty && currentBoot==recordedBoot &&
        !known.contains(where:{$0.value==id && $0.key != key}) &&
        !active.values.contains(id)
    }
    // A soft-disconnected Apple Silicon display can vanish from BOTH display lists.
    // Retry an ID cached immediately before disabling, only within the same boot,
    // only for enabling, and never if macOS now associates the ID with another screen.
    static func resolveForEnable(_ key:String)->CGDirectDisplayID? {
        let known=all(), live=active()
        if let id=known[key] ?? live[key] { return id }
        guard let record=recoveryIDs()[key],
              acceptableFallback(record.id,key:key,known:known,active:live,currentBoot:bootSession,recordedBoot:record.boot),
              CGDisplayIsActive(record.id)==0 else { return nil }
        return record.id
    }
    static var supported:Bool { list != nil && toggle != nil && !all().isEmpty }
    static func active() -> [String:CGDirectDisplayID] {
        var count:UInt32=0
        guard CGGetActiveDisplayList(0,nil,&count) == .success, count>0, count<=64 else { return [:] }
        var ids=[CGDirectDisplayID](repeating:0,count:Int(count))
        guard CGGetActiveDisplayList(count,&ids,&count) == .success, count<=ids.count else { return [:] }
        var result:[String:CGDirectDisplayID]=[:]
        for id in ids.prefix(Int(count)) { if let key=uuid(id) { result[key]=id } }
        return result
    }
    static func usableActive() -> Set<String> { Set(active().filter { CGDisplayVendorNumber($0.value) != 0 && CGDisplayModelNumber($0.value) != 0 && CGDisplayIsAsleep($0.value)==0 }.keys) }
    static func canDisable(_ key:String, active:Set<String>, usable:Set<String>) -> Bool {
        active.contains(key) && !usable.subtracting([key]).isEmpty
    }
    static func set(_ key:String, enabled:Bool) throws {
        let before=active()
        if (before[key] != nil)==enabled { return }
        guard let toggle, let id=(enabled ? resolveForEnable(key) : before[key]) else { throw DisplayFailure.powerUnavailable }
        if !enabled {
            let usable=usableActive()
            guard canDisable(key,active:Set(before.keys),usable:usable) else { throw DisplayFailure.lastDisplay }
            try cache(key,id)
        }
        var config:CGDisplayConfigRef?
        let begin=CGBeginDisplayConfiguration(&config)
        guard begin == .success, let config else { throw DisplayFailure.core(begin.rawValue) }
        let code=toggle(config,id,enabled)
        guard code == .success else { CGCancelDisplayConfiguration(config); throw DisplayFailure.core(code.rawValue) }
        let complete=CGCompleteDisplayConfiguration(config,.forSession)
        guard complete == .success else { throw DisplayFailure.core(complete.rawValue) }
        let until=Date().addingTimeInterval(4)
        repeat {
            RunLoop.current.run(until:Date().addingTimeInterval(0.15))
            if (active()[key] != nil)==enabled { return }
        } while Date()<until
        throw DisplayFailure.powerVerify
    }
}
final class Store: ObservableObject {
    @Published var presets: [Preset] = []
    private let url: URL
    var loadError: String?
    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Display Presets/presets.json")
        if FileManager.default.fileExists(atPath:self.url.path) {
            do { presets = try JSONDecoder().decode([Preset].self,from:Data(contentsOf:self.url)) }
            catch { loadError = "Impossibile leggere i preset salvati. Il file originale non verrà sovrascritto." }
        }
    }
    func commit(_ values: [Preset]) throws {
        if let loadError { throw NSError(domain:"DisplayPresets",code:1,userInfo:[NSLocalizedDescriptionKey:L.t(loadError)]) }
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(values).write(to:url,options:.atomic)
        presets = values
    }
    func save(_ p: Preset) throws {
        var values = presets
        if let index = values.firstIndex(where:{$0.id == p.id}) { values[index] = p.normalized }
        else { values.append(p.normalized) }
        try commit(values)
    }
}

struct ArrangementView: View {
    @Binding var preset: Preset
    @Binding var selected: String
    @State private var dragID: String?
    @State private var offset: CGSize = .zero
    var body: some View {
        GeometryReader { geo in
            let bounds = preset.monitors.reduce(CGRect.null){$0.union($1.rect)}
            let scale = min((geo.size.width-44)/max(bounds.width,1),(geo.size.height-44)/max(bounds.height,1),0.22)
            let ox = (geo.size.width-bounds.width*scale)/2-bounds.minX*scale
            let oy = (geo.size.height-bounds.height*scale)/2-bounds.minY*scale
            ZStack {
                RoundedRectangle(cornerRadius:12).fill(Color.primary.opacity(0.055))
                ForEach(preset.monitors) { m in
                    tile(m, scale: scale)
                        .position(x:ox+(CGFloat(m.x)+CGFloat(m.w)/2)*scale,y:oy+(CGFloat(m.y)+CGFloat(m.h)/2)*scale)
                        .offset(dragID == m.id ? offset : .zero)
                        .onTapGesture { selected = m.id }
                        .gesture(drag(m, scale: scale))

                }
            }
        }.frame(height:200)
    }
    func tile(_ m:Monitor, scale:CGFloat) -> some View {
        let active = selected == m.id
        let isMain = preset.primary == m.id
        let width = max(16,CGFloat(m.w)*scale-3)
        let height = max(16,CGFloat(m.h)*scale-3)
        let fill:Color = active ? .accentColor : Color(nsColor:.systemGray).opacity(0.92)
        return VStack(spacing:4) {
            if isMain { Capsule().fill(Color.white).frame(width:max(12,width-16),height:4) }
            Spacer(minLength:0)
            Image(systemName:m.builtIn ? "laptopcomputer" : "display").font(.system(size:22,weight:.medium))
            Text(m.displayName).font(.system(size:12,weight:.medium)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength:0)
        }
        .padding(6).frame(width:width,height:height)
        .foregroundStyle(Color.white)
        .background(RoundedRectangle(cornerRadius:7).fill(fill))
        .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(active ? Color.primary.opacity(0.35) : Color.clear,lineWidth:2))
        .accessibilityLabel(Text(m.displayName + (isMain ? L.t(", principale") : "")))
        .help(Text(L.t("Trascina per spostare ") + m.displayName))
    }
    func drag(_ m:Monitor, scale:CGFloat) -> some Gesture {
        DragGesture(minimumDistance:3).onChanged { v in
            selected=m.id; dragID=m.id; offset=v.translation
        }.onEnded { v in
            move(m,dx:Int(v.translation.width/scale),dy:Int(v.translation.height/scale))
            dragID=nil; offset = .zero
        }
    }
    func move(_ m: Monitor, dx: Int, dy: Int) {
        guard let i = preset.monitors.firstIndex(where:{$0.id == m.id}) else { return }
        let nx = m.x+dx, ny = m.y+dy
        var candidates: [(Int,Int)] = []
        for other in preset.monitors where other.id != m.id {
            let y = min(max(ny, other.y-m.h+1),other.y+other.h-1)
            let x = min(max(nx, other.x-m.w+1),other.x+other.w-1)
            candidates += [(other.x-m.w,y),(other.x+other.w,y),(x,other.y-m.h),(x,other.y+other.h),
                           (other.x-m.w,other.y),(other.x+other.w,other.y),(other.x,other.y-m.h),(other.x,other.y+other.h)]
        }
        let ranked = candidates.sorted { hypot(Double($0.0-nx),Double($0.1-ny)) < hypot(Double($1.0-nx),Double($1.1-ny)) }
        for (x,y) in ranked {
            var next = preset; next.monitors[i].x=x; next.monitors[i].y=y
            if next.valid { preset=next.normalized; return }
        }
    }
}

struct Editor: View {
    @State var preset: Preset
    @State var selected: String
    var existing: Bool
    var onSave: (Preset)->Void
    var onCancel: ()->Void
    var onDelete: ()->Void
    @State private var deleting = false
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:5) {
                    Text(existing ? L.t("Modifica preset") : L.t("Nuovo preset")).font(.system(size:29,weight:.bold))
                    Text(L.t("Organizza i monitor e scegli lo schermo principale.")).foregroundStyle(.secondary)
                    Text(L.t("Le modifiche saranno applicate solo quando selezionerai il preset.")).font(.system(size:13)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:"rectangle.on.rectangle").font(.system(size:30,weight:.light)).foregroundStyle(.secondary)
            }
            VStack(alignment:.leading,spacing:6) {
                Text(L.t("Nome del preset")).font(.system(size:15,weight:.semibold))
                TextField(L.t("Es. Lavoro"),text:$preset.name).textFieldStyle(.roundedBorder)
            }
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text(L.t("Schermi nel preset")).font(.system(size:16,weight:.semibold))
                    Spacer()
                    Text(L.active(preset.monitors.count)).font(.system(size:13)).foregroundStyle(.secondary)
                }
                ForEach(preset.allMonitors) { m in
                    let isOn=preset.monitors.contains{$0.id==m.id}
                    HStack(spacing:10) {
                        Image(systemName:m.builtIn ? "laptopcomputer" : "display")
                            .frame(width:22).foregroundStyle(isOn ? Color.primary : Color.secondary)
                        Text(m.displayName).foregroundStyle(isOn ? Color.primary : Color.secondary)
                        if preset.primary==m.id {
                            Text(L.t("Principale")).font(.system(size:13,weight:.medium)).foregroundStyle(Color.accentColor)
                        }
                        Spacer()
                        Toggle(isOn ? L.t("Attivo") : L.t("Disattivato"),isOn:Binding(
                            get:{preset.monitors.contains{$0.id==m.id}},
                            set:{on in
                                preset.setMonitor(m.id,enabled:on)
                                if !preset.monitors.contains(where:{$0.id==selected}) { selected=preset.primary }
                            }))
                            .toggleStyle(.switch).controlSize(.regular)
                            .disabled(isOn && preset.monitors.count==1)
                            .accessibilityLabel(L.t("Attiva nel preset ")+m.displayName)
                            .help(L.t("Modifica solo il preset, non lo schermo reale"))
                    }
                }
            }
            .padding(12)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:10))
            ArrangementView(preset:$preset,selected:$selected)
            HStack {
                Label(L.t("Trascina gli schermi per spostarli."),systemImage:"cursorarrow.rays").font(.system(size:13)).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button(L.t("In orizzontale")) { arrange(vertical:false) }
                    Button(L.t("In verticale")) { arrange(vertical:true) }
                    Divider()
                    Button(L.t("Sposta selezionato a sinistra")) { reorder(-1) }
                    Button(L.t("Sposta selezionato a destra")) { reorder(1) }
                } label: { Label(L.t("Disponi"),systemImage:"rectangle.split.2x1") }
            }
            HStack {
                Picker(L.t("Schermo"),selection:$selected) {
                    ForEach(preset.monitors) { m in Text(m.displayName + (preset.primary == m.id ? L.t(" (principale)") : "")).tag(m.id) }
                }
                Button(L.t("Imposta come principale")) {
                    preset.primary = selected; preset = preset.normalized
                }.disabled(selected == preset.primary)
            }
            if !preset.valid { Label(L.t("Gli schermi devono essere adiacenti e non sovrapposti."),systemImage:"exclamationmark.triangle").foregroundStyle(.orange).font(.system(size:13)) }
            Divider()
            HStack {
                if existing { Button(role:.destructive) { deleting=true } label:{ Label(L.t("Elimina"),systemImage:"trash") } }
                Spacer()
                Button(L.t("Annulla"),action:onCancel).keyboardShortcut(.cancelAction)
                Button(L.t("Salva preset")) {
                    var p=preset; p.name=p.name.trimmingCharacters(in:.whitespacesAndNewlines); onSave(p.normalized)
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(preset.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !preset.valid)
            }
        }
        .font(.system(size:15)).padding(24).frame(width:610)
        .alert(L.t("Eliminare questo preset?"),isPresented:$deleting) {
            Button(L.t("Elimina"),role:.destructive,action:onDelete); Button(L.t("Annulla"),role:.cancel){}
        } message:{Text(L.t("La disposizione attuale degli schermi non cambierà."))}
    }
    func reorder(_ step:Int) {
        var order=preset.monitors.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard let i=order.firstIndex(where:{$0.id == selected}), order.indices.contains(i+step) else { return }
        order.swapAt(i,i+step)
        var x=0
        preset.monitors=order.map { m in var n=m; n.x=x; n.y=0; x += n.w; return n }
        preset=preset.normalized
    }
    func arrange(vertical:Bool) {
        let order = preset.monitors.sorted { vertical ? $0.y < $1.y : $0.x < $1.x }
        var cursor=0
        preset.monitors=order.map { m in
            var n=m; n.x=vertical ? 0 : cursor; n.y=vertical ? cursor : 0
            cursor += vertical ? m.h : m.w; return n
        }
        preset=preset.normalized
    }
}

enum DashboardTab: String, Hashable, CaseIterable {
    case presets, displays, settings
    var title:String { title(in:L.language) }
    func title(in language:AppLanguage)->String {
        switch self { case .presets:return L.t("Preset",language:language); case .displays:return L.t("Schermi",language:language); case .settings:return L.t("Impostazioni",language:language) }
    }
    var symbol:String {
        switch self { case .presets:return "square.stack"; case .displays:return "display.2"; case .settings:return "gearshape" }
    }
    var toolbarID:NSToolbarItem.Identifier { NSToolbarItem.Identifier("panel."+rawValue) }
}
// Every panel uses the same slot width, derived from the longest localized title.
struct PanelToolbarButton:View {
    @ObservedObject var navigation:DashboardNavigation
    var tab:DashboardTab
    var width:CGFloat
    var action:()->Void
    @State private var hovered=false
    var selected:Bool { navigation.tab==tab }
    static var equalWidth:CGFloat {
        let font=NSFont.systemFont(ofSize:14,weight:.medium)
        let longest=DashboardTab.allCases.flatMap { tab in AppLanguage.allCases.map {
            (tab.title(in:$0) as NSString).size(withAttributes:[.font:font]).width
        } }.max() ?? 0
        return max(104,ceil(longest+30))
    }
    static let height:CGFloat=52
    var body:some View {
        Button(action:action) {
            VStack(spacing:3) {
                Image(systemName:tab.symbol)
                    .font(.system(size:22,weight:.regular))
                    .frame(width:32,height:23,alignment:.center)
                Text(tab.title)
                    .font(.system(size:13,weight:.medium))
                    .lineLimit(1)
                    .frame(height:15,alignment:.center)
            }
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            .padding(.horizontal,10)
            .padding(.vertical,5)
            .frame(width:width,height:Self.height,alignment:.center)
            .background {
                RoundedRectangle(cornerRadius:10)
                    .fill(Color.primary.opacity(!selected && hovered ? 0.055 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius:10))
        }
        .buttonStyle(.plain)
        .onHover { hovered=$0 }
        .disabled(navigation.editorDraft != nil)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(tab.title)
    }
}
struct EditorRequest:Identifiable {
    let id=UUID()
    var preset:Preset
    var existing:Bool
}
struct DashboardStatus:Equatable {
    var current:Preset?=nil
    var disabled:[Monitor]=[]
    var powerSupported=false
    var loginEnabled=false
    var hasPrevious=false
    func incompatibility(_ p:Preset)->String? {
        guard p.valid else { return L.t("Disposizione non valida") }
        guard let c=current else { return L.t("Schermi non disponibili") }
        let active=Set(c.monitors.map(\.id))
        let available=active.union(c.inactiveIDs)
        let required=Set(p.monitors.map(\.id))
        let missing=p.monitors.filter{!available.contains($0.id)}
        if !missing.isEmpty { return L.t("Manca: ")+missing.map(\.displayName).joined(separator:", ") }
        // Do not turn off unlisted screens, particularly a monitor newly plugged in.
        // Only screens recorded as OFF may be disabled automatically.
        let extras=c.monitors.filter{!required.contains($0.id) && !p.inactiveIDs.contains($0.id)}
        if !extras.isEmpty { return L.t("Schermi aggiuntivi: ")+extras.map(\.displayName).joined(separator:", ") }
        if active != required {
            return powerSupported ? nil : L.t("Controllo schermi non disponibile")
        }
        // A display that was saved OFF is optional when not physically present.
        if !p.inactiveIDs.isEmpty { return nil }
        return p.compatible(c) ? nil : L.t("Risoluzioni non corrispondenti")
    }
    func compatible(_ p:Preset)->Bool { incompatibility(p)==nil }
}
final class DashboardNavigation: ObservableObject {
    @Published var tab:DashboardTab = .presets
    @Published var language:AppLanguage=L.language
    @Published var status=DashboardStatus()
    @Published var editorDraft:EditorRequest?
}
struct Dashboard: View {
    @ObservedObject var store: Store
    @ObservedObject var navigation:DashboardNavigation
    var current:Preset? { navigation.status.current }
    var disabled:[Monitor] { navigation.status.disabled }
    var powerSupported:Bool { navigation.status.powerSupported }
    var loginEnabled:Bool { navigation.status.loginEnabled }
    var hasPrevious:Bool { navigation.status.hasPrevious }
    var onNew: () -> Void
    var onEdit: (Preset) -> Void
    var onApply: (Preset) -> Void
    var onRefresh: () -> Void
    var onToggle:(Monitor,Bool)->Void
    var onRestore:()->Void
    var onSave:(Preset)->Void
    var onDelete:(UUID)->Void
    var onEditorDismiss:()->Void
    var onLogin:()->Void
    var onLanguage:(AppLanguage)->Void
    var onUndo:()->Void
    var onSystemSettings:()->Void
    var onQuit:()->Void

    var body: some View {
        Group {
            switch navigation.tab {
            case .presets: presetsPane
            case .displays: displaysPane
            case .settings: settingsPane
            }
        }
        .padding(8)
        .font(.system(size:15)).frame(width:710,height:530)
        .sheet(item:$navigation.editorDraft,onDismiss:onEditorDismiss) { request in
            Editor(preset:request.preset,selected:request.preset.primary,existing:request.existing,
                   onSave:onSave,onCancel:{ navigation.editorDraft=nil },
                   onDelete:{ onDelete(request.preset.id) })
        }
    }
    func heading(_ title:String,_ detail:String,icon:String) -> some View {
        HStack(spacing:12) {
            Image(systemName:icon)
                .font(.system(size:26,weight:.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width:52,height:52)
                .background(Color.accentColor.opacity(0.10),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.system(size:24,weight:.bold))
                Text(detail).font(.system(size:15)).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
    var presetsPane:some View {
        VStack(alignment:.leading,spacing:16) {
            heading(L.t("I tuoi preset"),L.t("Passa da una postazione all’altra con un clic."),icon:"square.stack")
            if store.presets.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"square.stack").font(.system(size:30)).foregroundStyle(.secondary)
                    Text(L.t("Nessun preset")).font(.system(size:16,weight:.semibold))
                    Text(L.t("Crea un preset per memorizzare schermi, disposizione e monitor principale."))
                        .font(.system(size:15)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    .padding(20).background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:12))
            } else {
                ScrollView {
                    VStack(spacing:0) {
                        ForEach(store.presets) { p in
                            let active=current.map { p.matchesActual($0) } == true
                            let issue=navigation.status.incompatibility(p)
                            let allowed=issue == nil
                            HStack(spacing:12) {
                                Image(systemName:p.monitors.count>1 ? "rectangle.on.rectangle" : "display")
                                    .font(.system(size:22,weight:.medium))
                                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                                    .frame(width:42,height:42)
                                    .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:8))
                                VStack(alignment:.leading,spacing:4) {
                                    Text(p.name).font(.system(size:16,weight:.semibold)).lineLimit(1)
                                    Text((p.monitors.first(where:{$0.id==p.primary})?.displayName ?? L.t("Schermo principale")) + (" · "+L.active(p.monitors.count)) + (p.inactiveIDs.isEmpty ? "" : (" · "+L.off(p.inactiveIDs.count))))
                                        .font(.system(size:13)).foregroundStyle(.secondary).lineLimit(1)
                                    if let issue, !active { Text(issue).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
                                }
                                Spacer()
                                Button { onEdit(p) } label: {
                                    Image(systemName:"pencil")
                                        .font(.system(size:15,weight:.medium))
                                        .frame(width:24,height:22)
                                }
                                .buttonStyle(.bordered)
                                .help(L.t("Modifica ")+p.name).accessibilityLabel(L.t("Modifica ")+p.name)
                                if active {
                                    Image(systemName:"checkmark.circle.fill")
                                        .font(.system(size:25,weight:.medium))
                                        .foregroundStyle(Color(nsColor:.systemGreen))
                                        .frame(width:36,height:32)
                                        .help(p.name+L.t(" è attualmente in uso"))
                                        .accessibilityLabel(p.name+L.t(" in uso"))
                                } else {
                                    Button { onApply(p) } label: {
                                        Image(systemName:allowed ? "play.circle.fill" : "minus.circle")
                                            .font(.system(size:25,weight:.medium))
                                            .foregroundStyle(allowed ? Color.accentColor : Color.secondary)
                                            .frame(width:36,height:32)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!allowed)
                                    .help(allowed ? L.t("Applica ")+p.name : (issue ?? p.name+L.t(" non disponibile")))
                                    .accessibilityLabel(allowed ? L.t("Applica ")+p.name : p.name+L.t(" non disponibile"))
                                }
                            }.padding(.vertical,11).padding(.horizontal,12)
                            if p.id != store.presets.last?.id { Divider().padding(.leading,62) }
                        }
                    }.background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
                }
            }
            Divider()
            HStack {
                Spacer()
                Button(action:onNew) { Label(L.t("Nuovo preset"),systemImage:"plus") }
                    .buttonStyle(.borderedProminent).disabled(current == nil).keyboardShortcut("n",modifiers:.command)
            }
            Text(L.t("I preset sono disponibili anche dalla barra dei menu."))
                .font(.system(size:13)).foregroundStyle(.secondary)
        }.padding(18)
    }
    var displaysPane:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                heading(L.t("Schermi"),L.t("Controlla la configurazione reale dei monitor collegati."),icon:"display.2")
                Button(action:onRefresh) { Image(systemName:"arrow.clockwise") }
                    .help(L.t("Aggiorna monitor")).accessibilityLabel(L.t("Aggiorna monitor"))
            }
            ScrollView {
                VStack(alignment:.leading,spacing:0) {
                    if let current {
                        ForEach(current.monitors) { m in
                            HStack(spacing:12) {
                                Image(systemName:m.builtIn ? "laptopcomputer" : "display")
                                    .font(.system(size:22,weight:.medium)).frame(width:42).foregroundStyle(.secondary)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(m.displayName).font(.system(size:16,weight:.semibold)).lineLimit(1)
                                    Text("\(m.w) × \(m.h) · " + (m.id == current.primary ? L.t("Principale") : L.t("Esteso")))
                                        .font(.system(size:13)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if m.id==current.primary { Text(L.t("Principale")).font(.system(size:13,weight:.medium)).foregroundStyle(Color.accentColor) }
                                Button { onToggle(m,false) } label:{ Label(L.t("Disattiva"),systemImage:"power") }
                                    .help(L.t("Disattiva ")+m.displayName).accessibilityLabel(L.t("Disattiva ")+m.displayName)
                                    .disabled(!powerSupported || current.monitors.count<2)
                            }.padding(13)
                            Divider().padding(.leading,62)
                        }
                    } else {
                        Label(L.t("Schermi non disponibili. Collega i monitor e aggiorna."),systemImage:"exclamationmark.triangle")
                            .foregroundStyle(.secondary).padding(14)
                    }
                    ForEach(disabled) { m in
                        HStack(spacing:12) {
                            Image(systemName:m.builtIn ? "laptopcomputer" : "display")
                                .font(.system(size:22,weight:.medium)).frame(width:42).foregroundStyle(.secondary)
                            VStack(alignment:.leading,spacing:4) {
                                Text(m.displayName).font(.system(size:16,weight:.semibold)).foregroundStyle(.secondary)
                                Text(L.t("Disattivato")).font(.system(size:13)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { onToggle(m,true) } label:{Label(L.t("Riattiva"),systemImage:"power")}
                                .help(L.t("Riattiva ")+m.displayName).accessibilityLabel(L.t("Riattiva ")+m.displayName).disabled(!powerSupported)
                        }.padding(13)
                        Divider().padding(.leading,62)
                    }
                }.background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
            }
            HStack {
                Button(action:onRestore) { Label(L.t("Riattiva tutti"),systemImage:"arrow.clockwise") }.disabled(disabled.isEmpty)
                Spacer()
                Button(action:onUndo) { Label(L.t("Ripristina disposizione precedente"),systemImage:"arrow.uturn.backward") }.disabled(!hasPrevious)
            }
            Text(L.t("Gli interventi in questa scheda modificano gli schermi reali. Lo spegnimento ha un ripristino automatico dopo 15 secondi se non confermato."))
                .font(.system(size:13)).foregroundStyle(.secondary)
        }.padding(18)
    }
    var settingsPane:some View {
        VStack(alignment:.leading,spacing:16) {
            heading(L.t("Impostazioni"),L.t("Personalizza il comportamento di Display Presets."),icon:"gearshape")
            GroupBox(L.t("Generali")) {
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(L.t("Lingua dell’app")).font(.system(size:16,weight:.semibold))
                            Text(L.t("Scegli la lingua dell’interfaccia.")).font(.system(size:13)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker(L.t("Lingua"),selection:Binding(
                            get:{ navigation.language },
                            set:{ onLanguage($0) })) {
                            ForEach(AppLanguage.allCases) { lang in Text(lang.name).tag(lang) }
                        }.labelsHidden().frame(width:145)
                    }
                    Divider()
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(L.t("Apri all’accesso")).font(.system(size:16,weight:.semibold))
                            Text(L.t("Avvia Display Presets automaticamente quando accedi al Mac.")).font(.system(size:13)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle(L.t("Apri all’accesso"),isOn:Binding(get:{loginEnabled},set:{_ in onLogin()}))
                            .labelsHidden().toggleStyle(.switch).accessibilityLabel(L.t("Apri all’accesso"))
                    }
                    Divider()
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(L.t("Impostazioni schermi macOS")).font(.system(size:16,weight:.semibold))
                            Text(L.t("Risoluzioni, luminosità, frequenza e altre opzioni di sistema.")).font(.system(size:13)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L.t("Apri…"),action:onSystemSettings)
                    }
                }.padding(8)
            }
            GroupBox(L.t("Informazioni")) {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text("Display Presets").fontWeight(.medium)
                        Spacer()
                        Text(L.t("Versione ")+(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.5.2")).foregroundStyle(.secondary)
                    }
                    Text(L.t("Utility nativa macOS. Preset salvati solo sul tuo Mac."))
                        .font(.system(size:13)).foregroundStyle(.secondary)
                }.padding(8)
            }
            Spacer()
            HStack {
                Text(L.t("La finestra può essere chiusa senza uscire dall’app.")).font(.system(size:13)).foregroundStyle(.secondary)
                Spacer()
                Button(L.t("Esci da Display Presets"),action:onQuit)
            }
        }.padding(18)
    }
}

final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate, NSToolbarDelegate {
    let store=Store()
    let navigation=DashboardNavigation()
    var status:NSStatusItem!
    var editor:NSWindow?
    var dashboard:NSWindow?
    var previous:Preset?
    var applying=false
    var inactive:[Monitor] = (try? JSONDecoder().decode([Monitor].self,from:UserDefaults.standard.data(forKey:"inactiveMonitors") ?? Data())) ?? []
    func saveInactive() { UserDefaults.standard.set(try? JSONEncoder().encode(inactive),forKey:"inactiveMonitors") }
    func currentPreset() throws -> Preset {
        var p=try DisplayEngine.snapshot().0
        let live=Set(p.monitors.map(\.id))
        let oldInactive=inactive
        inactive.removeAll { live.contains($0.id) }
        if oldInactive != inactive { saveInactive() }
        p.inactive=inactive.filter { DisplayPower.resolveForEnable($0.id) != nil }
        return p
    }
    // A monitor saved OFF is optional; active requirements must be available.
    func canApply(_ p:Preset) -> Bool {
        DashboardStatus(current:try? currentPreset(),powerSupported:DisplayPower.supported).compatible(p)
    }
    func remember(_ m:Monitor) {
        if !inactive.contains(where:{$0.id==m.id}) { inactive.append(m) }
        saveInactive()
    }
    func transition(_ p:Preset, option:CGConfigureOption) throws {
        let desired=Set(p.monitors.map(\.id))
        let declared=desired.union(p.inactiveIDs)
        guard Set(DisplayPower.active().keys).isSubset(of:declared) else { throw DisplayFailure.mismatch }
        for m in p.monitors where DisplayPower.active()[m.id]==nil { try DisplayPower.set(m.id,enabled:true) }
        let now=try DisplayEngine.snapshot().0
        guard Set(now.monitors.map(\.id)).isSubset(of:declared) else { throw DisplayFailure.mismatch }
        for m in now.monitors where p.inactiveIDs.contains(m.id) {
            remember(m)
            try DisplayPower.set(m.id,enabled:false)
            // Do not commit an OFF that cannot be found again by stable UUID.
            guard DisplayPower.resolveForEnable(m.id) != nil else { throw DisplayFailure.powerVerify }
        }
        let layout=p.fitted(to:try DisplayEngine.snapshot().0)
        try DisplayEngine.configure(layout,option:option)
        _=try currentPreset()
    }
    func restore(_ old:Preset) throws {
        // Enable the previous screens first, then restore their geometry.
        try transition(old,option:.forSession)
    }
    func confirmChange(_ title:String) -> Bool {
        NSApp.activate(ignoringOtherApps:true)
        let alert=NSAlert(); alert.messageText=title
        alert.informativeText=L.countdown(15)
        alert.addButton(withTitle:L.t("Mantieni")); alert.addButton(withTitle:L.t("Ripristina"))
        alert.buttons[0].keyEquivalent="\r"; alert.buttons[1].keyEquivalent="\u{1b}"
        var remaining=15
        let timer=Timer(timeInterval:1,repeats:true){ _ in
            remaining -= 1
            alert.informativeText=L.countdown(max(remaining,0))
            if remaining<=0 { NSApp.abortModal() }
        }
        RunLoop.main.add(timer,forMode:.common); RunLoop.main.add(timer,forMode:.modalPanel)
        let response=alert.runModal(); timer.invalidate(); alert.window.orderOut(nil)
        return response == .alertFirstButtonReturn
    }
    func toggleMonitor(_ m:Monitor, enabled:Bool) {
        guard !applying else { return }
        applying=true; defer { applying=false; if dashboard?.isVisible==true { refreshDashboard() } }
        withError {
            let old=try currentPreset()
            guard DisplayPower.supported else { throw DisplayFailure.powerUnavailable }
            if !enabled { remember(m) }
            do {
                try DisplayPower.set(m.id,enabled:enabled)
                if !enabled {
                    guard DisplayPower.resolveForEnable(m.id) != nil else { throw DisplayFailure.powerVerify }
                    if !confirmChange(L.t("Mantenere lo schermo disattivato?")) { try restore(old); return }
                }
                previous=old
                _=try currentPreset()
            } catch {
                try? restore(old)
                throw error
            }
        }
    }
    @objc func powerItem(_ sender:NSMenuItem) {
        guard let id=sender.representedObject as? String,let c=try? currentPreset() else { return }
        if let m=c.monitors.first(where:{$0.id==id}) { toggleMonitor(m,enabled:false) }
        else if let m=inactive.first(where:{$0.id==id}) { toggleMonitor(m,enabled:true) }
    }
    @objc func restoreAll() {
        guard !applying else { return }
        applying=true; defer { applying=false; if dashboard?.isVisible==true { refreshDashboard() } }
        withError {
            var failure:Error?
            for m in inactive where DisplayPower.active()[m.id]==nil {
                do { try DisplayPower.set(m.id,enabled:true) } catch { failure=error }
            }
            _=try currentPreset()
            if let failure { throw failure }
            if !inactive.isEmpty { throw DisplayFailure.powerVerify }
        }
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        status=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        status.button?.image=NSImage(systemSymbolName:"rectangle.on.rectangle",accessibilityDescription:"Display Presets")
        status.button?.image?.isTemplate=true
        status.button?.toolTip="Display Presets"
        let menu=NSMenu(); menu.delegate=self; status.menu=menu
        if let error=store.loadError { showError(L.t(error)) }
        if !inactive.isEmpty && DisplayPower.usableActive().isEmpty { restoreAll() }
        if CommandLine.arguments.contains("--preview") {
            let a=Monitor(id:"demo-a",name:"MacBook",x:0,y:0,w:1440,h:900,builtIn:true)
            let b=Monitor(id:"demo-b",name:L.t("Display sinistro"),x:-1920,y:0,w:1920,h:1080,builtIn:false)
            let c=Monitor(id:"demo-c",name:L.t("Display destro"),x:1440,y:0,w:1920,h:1080,builtIn:false)
            let p=Preset(name:"Anteprima",monitors:[a,b,c],primary:a.id)
            let w=NSWindow(contentViewController:NSHostingController(rootView:Editor(preset:p,selected:p.primary,existing:false,onSave:{_ in NSApp.terminate(nil)},onCancel:{NSApp.terminate(nil)},onDelete:{})))
            w.title=L.t("Anteprima Display Presets"); w.isReleasedWhenClosed=false; w.center(); editor=w
            NSApp.activate(ignoringOtherApps:true); w.makeKeyAndOrderFront(nil)
        } else if !CommandLine.arguments.contains("--background") {
            DispatchQueue.main.async { [weak self] in self?.showDashboard() }
        }
        NotificationCenter.default.addObserver(self,selector:#selector(screenChanged),name:NSApplication.didChangeScreenParametersNotification,object:nil)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        showDashboard()
        return true
    }
    var screenRefresh:DispatchWorkItem?
    @objc func screenChanged() {
        if !applying && DisplayPower.usableActive().isEmpty && !inactive.isEmpty { restoreAll() }
        if dashboard?.isVisible == true && !applying { refreshDashboard() }
        screenRefresh?.cancel()
        let refresh=DispatchWorkItem { [weak self] in
            guard let self,!self.applying,self.dashboard?.isVisible==true else { return }
            self.refreshDashboard()
        }
        screenRefresh=refresh
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8,execute:refresh)
    }
    @objc func showDashboard() {
        refreshDashboard()
        NSApp.activate(ignoringOtherApps:true)
        dashboard?.makeKeyAndOrderFront(nil)
    }
    func refreshDashboard() {
        var current=try? currentPreset()
        // Snapshot IDs are ephemeral. Stabilize the presentation identity so an
        // unchanged screen configuration does not trigger a SwiftUI update.
        if let stable=navigation.status.current?.id { current?.id=stable }
        let next=DashboardStatus(current:current,disabled:inactive,powerSupported:DisplayPower.supported,
                                 loginEnabled:SMAppService.mainApp.status == .enabled,hasPrevious:previous != nil)
        if navigation.status != next { navigation.status=next }
        // Keep the same hosting controller and native tab container for the
        // lifetime of the window. Never recreate the content on sheet open/close.
        guard dashboard==nil else { return }
        let view=Dashboard(store:store,navigation:navigation,
            onNew:{[weak self] in self?.newPreset()},
            onEdit:{[weak self] p in self?.openEditor(p,existing:true)},
            onApply:{[weak self] p in DispatchQueue.main.async { self?.apply(p); self?.refreshDashboard() }},
            onRefresh:{[weak self] in self?.refreshDashboard()},
            onToggle:{[weak self] m,on in DispatchQueue.main.async { self?.toggleMonitor(m,enabled:on) }},
            onRestore:{[weak self] in DispatchQueue.main.async { self?.restoreAll() }},
            onSave:{[weak self] p in self?.withError { try self?.store.save(p); self?.navigation.editorDraft=nil }},
            onDelete:{[weak self] id in self?.withError { if let self { try self.store.commit(self.store.presets.filter{$0.id != id}); self.navigation.editorDraft=nil } }},
            onEditorDismiss:{[weak self] in self?.refreshDashboard()},
            onLogin:{[weak self] in DispatchQueue.main.async { self?.toggleLogin(); self?.refreshDashboard() }},
            onLanguage:{[weak self] lang in self?.setLanguage(lang)},
            onUndo:{[weak self] in DispatchQueue.main.async { self?.undo(); self?.refreshDashboard() }},
            onSystemSettings:{[weak self] in self?.openDisplays()},
            onQuit:{[weak self] in DispatchQueue.main.async { self?.quit() }})
        let host=NSHostingController(rootView:view)
        let w=NSWindow(contentViewController:host)
        w.styleMask=[.titled,.closable,.miniaturizable]
        w.isReleasedWhenClosed=false
        let toolbar=NSToolbar(identifier:"DisplayPresets.Preferences")
        toolbar.delegate=self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization=false
        toolbar.autosavesConfiguration=false
        w.toolbar=toolbar
        w.toolbarStyle = .preference
        dashboard=w
        selectPanel(navigation.tab)
        w.center()
    }
    // Standard AppKit preferences toolbar: large SF Symbol, label below, native selection.
    func toolbarAllowedItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier] {
        DashboardTab.allCases.map(\.toolbarID)
    }
    func toolbarDefaultItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier] {
        DashboardTab.allCases.map(\.toolbarID)
    }
    func toolbarSelectableItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier] {
        DashboardTab.allCases.map(\.toolbarID)
    }
    func toolbar(_ toolbar:NSToolbar,itemForItemIdentifier itemIdentifier:NSToolbarItem.Identifier,willBeInsertedIntoToolbar flag:Bool)->NSToolbarItem? {
        guard let tab=DashboardTab.allCases.first(where:{$0.toolbarID==itemIdentifier}) else { return nil }
        let item=NSToolbarItem(itemIdentifier:itemIdentifier)
        item.label=tab.title
        item.paletteLabel=tab.title
        item.toolTip=tab.title
        // The native toolbar container remains; a constrained view guarantees
        // equal-width selection frames regardless of the label length.
        let width=PanelToolbarButton.equalWidth
        let host=NSHostingView(rootView:PanelToolbarButton(navigation:navigation,tab:tab,width:width,
            action:{[weak self] in
                guard let self,self.navigation.editorDraft==nil else { return }
                self.selectPanel(tab)
            }))
        host.translatesAutoresizingMaskIntoConstraints=false
        host.frame=NSRect(x:0,y:0,width:width,height:PanelToolbarButton.height)
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(equalToConstant:width),
            host.heightAnchor.constraint(equalToConstant:PanelToolbarButton.height)
        ])
        item.view=host
        item.isEnabled=true
        return item
    }
    @objc func selectToolbarPanel(_ sender:NSToolbarItem) {
        guard navigation.editorDraft==nil,
              let tab=DashboardTab.allCases.first(where:{$0.toolbarID==sender.itemIdentifier}) else { return }
        selectPanel(tab)
    }
    func selectPanel(_ tab:DashboardTab) {
        if navigation.tab != tab { navigation.tab=tab }
        dashboard?.toolbar?.selectedItemIdentifier=tab.toolbarID
        dashboard?.title=tab.title
    }
    func setLanguage(_ language:AppLanguage) {
        guard navigation.language != language else { return }
        UserDefaults.standard.set(language.rawValue,forKey:L.preferenceKey)
        navigation.language=language
        for item in dashboard?.toolbar?.items ?? [] {
            if let tab=DashboardTab.allCases.first(where:{$0.toolbarID==item.itemIdentifier}) {
                item.label=tab.title; item.paletteLabel=tab.title; item.toolTip=tab.title
            }
        }
        dashboard?.title=navigation.tab.title
    }
    func menuNeedsUpdate(_ menu:NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems=false
        let current=try? currentPreset()
        menu.addItem(item(L.t("Apri Display Presets…"),#selector(showDashboard),symbol:"rectangle.on.rectangle"))
        menu.addItem(.separator())
        if store.presets.isEmpty {
            let empty=NSMenuItem(title:L.t("Nessun preset salvato"),action:nil,keyEquivalent:"")
            empty.isEnabled=false; menu.addItem(empty)
        }
        for p in store.presets {
            let i=item(p.name,#selector(applyItem(_:)),symbol:"display",represented:p.id.uuidString)
            if let current {
                let issue=DashboardStatus(current:current,powerSupported:DisplayPower.supported).incompatibility(p)
                i.isEnabled=issue==nil && !applying && navigation.editorDraft == nil
                i.state=p.matchesActual(current) ? .on : .off
                if let issue { i.toolTip=issue }
            } else { i.isEnabled=false }
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let create=item(L.t("Nuovo preset…"),#selector(newPreset),symbol:"plus")
        create.keyEquivalent="n"; create.keyEquivalentModifierMask=[.command]
        create.isEnabled=current != nil && !applying && navigation.editorDraft == nil
        menu.addItem(create)
    }
    func item(_ title:String,_ action:Selector,symbol:String,represented:String?=nil)->NSMenuItem {
        let i=NSMenuItem(title:title,action:action,keyEquivalent:""); i.target=self; i.representedObject=represented
        i.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil); i.image?.isTemplate=true; return i
    }
    func showError(_ text:String) { NSApp.activate(ignoringOtherApps:true); let a=NSAlert(); a.alertStyle = .warning; a.messageText="Display Presets"; a.informativeText=text; a.addButton(withTitle:"OK"); a.runModal() }
    func withError(_ f:() throws->Void) { do { try f() } catch { showError(error.localizedDescription) } }
    @objc func newPreset() { withError { var p=try currentPreset(); p.name="Preset \(store.presets.count+1)"; openEditor(p,existing:false) } }
    @objc func editItem(_ sender:NSMenuItem) { if let p=store.presets.first(where:{$0.id.uuidString == sender.representedObject as? String}) { openEditor(p,existing:true) } }
    func openEditor(_ p:Preset,existing:Bool) {
        if navigation.editorDraft != nil {
            if dashboard?.isVisible != true { showDashboard() }
            return
        }
        selectPanel(.presets)
        // Menu bar entry may open a hidden window. An in-window button should
        // not reactivate or resize the existing window before presenting a sheet.
        if dashboard?.isVisible != true { showDashboard() }
        navigation.editorDraft=EditorRequest(preset:p,existing:existing)
    }
    @objc func applyItem(_ sender:NSMenuItem) {
        if let p=store.presets.first(where:{$0.id.uuidString == sender.representedObject as? String}) { DispatchQueue.main.async { [weak self] in self?.apply(p); self?.refreshDashboard() } }
    }
    func apply(_ p:Preset) {
        guard !applying else { return }
        applying=true; defer { applying=false }
        withError {
            let old=try currentPreset()
            guard canApply(p) else { throw DisplayFailure.mismatch }
            if p.matchesActual(old) { return }
            let topologyChanged=Set(old.monitors.map(\.id)) != Set(p.monitors.map(\.id))
            do {
                if topologyChanged { try transition(p,option:.forSession) }
                else { try DisplayEngine.configure(p.fitted(to:old),option:.forSession) }
                RunLoop.current.run(until:Date().addingTimeInterval(0.8))
                guard let actual=try? currentPreset(),p.matchesActual(actual) else { throw DisplayFailure.verification }
                if confirmChange(L.t("Mantenere questa disposizione?")) {
                    if !topologyChanged && p.inactiveIDs.isEmpty { try DisplayEngine.configure(p,option:.permanently) }
                    previous=old
                } else { try restore(old) }
            } catch {
                try? restore(old)
                throw error
            }
        }
    }
    @objc func undo() { if let p=previous { apply(p) } }
    @objc func openDisplays() { if let url=URL(string:"x-apple.systempreferences:com.apple.Displays-Settings.extension") { NSWorkspace.shared.open(url) } }
    @objc func toggleLogin() { withError { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } } }
    @objc func quit() {
        if !inactive.isEmpty { restoreAll() }
        NSApp.terminate(nil)
    }
}

func selfTest() {
    precondition(L.t("Schermi",language:.italian)=="Schermi")
    precondition(L.t("Schermi",language:.english)=="Displays")
    precondition(L.t("Salva preset",language:.english)=="Save Preset")
    precondition(L.t("Mantenere questa disposizione?",language:.english)=="Keep this arrangement?")
    let a=Monitor(id:"a",name:"MacBook",x:0,y:0,w:1440,h:900,builtIn:true)
    let b=Monitor(id:"b",name:"Left",x:-1920,y:0,w:1920,h:1080,builtIn:false)
    let c=Monitor(id:"c",name:"Right",x:1440,y:0,w:1920,h:1080,builtIn:false)
    let p=Preset(name:"Desk",monitors:[a,b,c],primary:"a")
    precondition(DisplayPower.canDisable("a",active:["a","b"],usable:["a","b"]))
    precondition(!DisplayPower.canDisable("a",active:["a"],usable:["a"]))
    precondition(!DisplayPower.canDisable("a",active:["a","virtual"],usable:["a"]))
    precondition(DisplayPower.acceptableFallback(3,key:"c",known:["a":1,"b":2],active:["a":1,"b":2],currentBoot:"boot",recordedBoot:"boot"))
    precondition(!DisplayPower.acceptableFallback(3,key:"c",known:["other":3],active:[:],currentBoot:"boot",recordedBoot:"boot"))
    precondition(!DisplayPower.acceptableFallback(3,key:"c",known:[:],active:["other":3],currentBoot:"boot",recordedBoot:"boot"))
    precondition(!DisplayPower.acceptableFallback(3,key:"c",known:[:],active:[:],currentBoot:"new",recordedBoot:"old"))
    var off=p; off.monitors.removeLast(); off.inactive=[c]
    precondition(off.valid && !off.sameLayout(p) && off.inactiveIDs==["c"])
    let legacy=try! JSONDecoder().decode(Preset.self,from:JSONEncoder().encode(p))
    precondition(legacy.inactive==nil && legacy.sameLayout(p))
    let encoded=try! JSONEncoder().encode(off)
    precondition(try! JSONDecoder().decode(Preset.self,from:encoded)==off)
    var draft=p
    draft.setMonitor("a",enabled:false)
    precondition(draft.valid && draft.primary != "a" && draft.inactiveIDs==["a"] && draft.monitors.count==2)
    draft.setMonitor("b",enabled:false)
    precondition(draft.valid && draft.monitors.count==1)
    draft.setMonitor("c",enabled:false)
    precondition(draft.valid && draft.monitors.count==1)
    draft.setMonitor("a",enabled:true); draft.setMonitor("b",enabled:true)
    precondition(draft.valid && draft.inactiveIDs.isEmpty && draft.monitors.count==3)
    var partial=p; partial.setMonitor("c",enabled:false)
    var resized=partial; resized.monitors[0].w=1200
    let fit=partial.fitted(to:resized)
    precondition(fit.valid && fit.inactiveIDs==["c"] && fit.monitors.first(where:{$0.id=="a"})?.w==1200)
    precondition(DashboardStatus(current:p,powerSupported:true).compatible(p))
    precondition(!DashboardStatus(current:nil,powerSupported:true).compatible(p))
    precondition(DashboardStatus(current:p,powerSupported:true).compatible(partial))
    precondition(!DashboardStatus(current:p,powerSupported:false).compatible(partial))
    // c is off in partial; a physical disconnect already satisfies OFF.
    var two=p; two.monitors.removeAll{$0.id=="c"}
    precondition(two.valid)
    let disconnected=DashboardStatus(current:two,powerSupported:true)
    precondition(disconnected.compatible(partial) && partial.matchesActual(two))
    precondition(!disconnected.compatible(p) && disconnected.incompatibility(p)==(L.t("Manca: ")+"Right"))
    precondition(DashboardStatus(current:p,powerSupported:true).compatible(p))
    // A known app-disabled display remains recoverable, unlike an absent active display.
    var softOff=two; softOff.inactive=[c]
    precondition(DashboardStatus(current:softOff,powerSupported:true).compatible(p))
    // Hotplug of an unlisted active device must never be treated as permission to switch it OFF.
    precondition(!DashboardStatus(current:p,powerSupported:true).compatible(two))
    precondition(DashboardStatus(current:p,powerSupported:true).incompatibility(two)==(L.t("Schermi aggiuntivi: ")+"Right"))
    // More than one inactive, absent screen: both remain optional.
    var only=p; only.setMonitor("b",enabled:false); only.setMonitor("c",enabled:false)
    var laptop=p; laptop.monitors=[a]
    precondition(DashboardStatus(current:laptop,powerSupported:false).compatible(only))
    precondition(only.matchesActual(laptop))
    precondition(!DashboardStatus(current:laptop,powerSupported:true).compatible(p))
    precondition(p.valid); var q=p; q.primary="b"; q=q.normalized
    precondition(q.valid && q.monitors[1].x==0 && q.monitors[0].x==1920 && p.compatible(q) && !p.sameLayout(q))
    var bad=p; bad.monitors[2].x=0; precondition(!bad.valid)
    bad=p; bad.monitors[2].x=1500; precondition(!bad.valid)
    bad=p; bad.monitors.removeLast(); precondition(!p.compatible(bad))
    let url=FileManager.default.temporaryDirectory.appendingPathComponent("display-presets-test-\(UUID().uuidString)/presets.json")
    defer { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) }
    do {
        let store=Store(url:url); try store.save(p); try store.save(q)
        precondition(Store(url:url).presets.count==1 && Store(url:url).presets[0].sameLayout(q))
        let recovery=url.deletingLastPathComponent().appendingPathComponent("recovery.json")
        try DisplayPower.cache("c",3,at:recovery,boot:"test-boot")
        precondition(DisplayPower.recoveryIDs(at:recovery)["c"]?.id==3)
        precondition(DisplayPower.recoveryIDs(at:recovery)["c"]?.boot=="test-boot")
        do { try DisplayPower.cache("c",3,at:recovery,boot:""); fatalError("accepted empty boot") } catch {}
        do { try DisplayPower.cache("c",3,at:url.appendingPathComponent("blocked.json"),boot:"test-boot"); fatalError("accepted invalid pathname") } catch {}
    }
    catch { fatalError(error.localizedDescription) }
    print("PASS: layout, primary, overlap, gap, topology, persistence, power safety, inactive preset migration, atomic recovery cache, editor toggles, adaptive geometry, optional OFF, missing required and hotplug compatibility, bilingual localization")
}
@MainActor func renderPreview(_ path:String) throws {
    _ = NSApplication.shared
    let a=Monitor(id:"demo-a",name:"MacBook",x:0,y:0,w:1440,h:900,builtIn:true)
    let b=Monitor(id:"demo-b",name:"Monitor 2",x:-1920,y:0,w:1920,h:1080,builtIn:false)
    let c=Monitor(id:"demo-c",name:"Monitor 3",x:1440,y:0,w:1920,h:1080,builtIn:false)
    let p=Preset(name:L.t("Postazione di lavoro"),monitors:[a,b,c],primary:a.id)
    let view=NSHostingView(rootView:Editor(preset:p,selected:p.primary,existing:false,onSave:{_ in},onCancel:{},onDelete:{}).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,.light))
    view.appearance=NSAppearance(named:.aqua)
    let size=view.fittingSize
    view.frame=NSRect(origin:.zero,size:size)
    view.layoutSubtreeIfNeeded()
    guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw DisplayFailure.unavailable }
    view.cacheDisplay(in:view.bounds,to:rep)
    guard let data=rep.representation(using:.png,properties:[:]) else { throw DisplayFailure.unavailable }
    try data.write(to:URL(fileURLWithPath:path))
}
@MainActor func renderDashboardPreview(_ path:String) throws {
    _=NSApplication.shared
    let a=Monitor(id:"demo-a",name:"Built-in Retina Display",x:0,y:1440,w:1440,h:900,builtIn:true)
    let b=Monitor(id:"demo-b",name:"Desk Display",x:0,y:0,w:2560,h:1440,builtIn:false)
    let c=Monitor(id:"demo-c",name:"Side Display",x:2560,y:0,w:1920,h:1080,builtIn:false)
    var work=Preset(name:"Work",monitors:[a,b,c],primary:b.id)
    work=work.normalized
    var focus=work; focus.id=UUID(); focus.name="Focus"; focus.setMonitor(c.id,enabled:false)
    var presentation=work; presentation.id=UUID(); presentation.name="Presentation"; presentation.primary=c.id; presentation=presentation.normalized
    let temp=FileManager.default.temporaryDirectory.appendingPathComponent("display-presets-preview-\(UUID().uuidString)/presets.json")
    defer { try? FileManager.default.removeItem(at:temp.deletingLastPathComponent()) }
    let store=Store(url:temp)
    try store.commit([work,focus,presentation])
    let navigation=DashboardNavigation()
    navigation.status=DashboardStatus(current:work,powerSupported:true)
    navigation.language = .english
    let dashboard=Dashboard(store:store,navigation:navigation,onNew:{},onEdit:{_ in},onApply:{_ in},onRefresh:{},onToggle:{_,_ in},onRestore:{},onSave:{_ in},onDelete:{_ in},onEditorDismiss:{},onLogin:{},onLanguage:{_ in},onUndo:{},onSystemSettings:{},onQuit:{})
    let content=VStack(spacing:0) {
        HStack(spacing:1) {
            ForEach(DashboardTab.allCases,id:\.self) { tab in
                PanelToolbarButton(navigation:navigation,tab:tab,width:PanelToolbarButton.equalWidth,action:{})
            }
        }.frame(maxWidth:.infinity).padding(.vertical,8).background(Color(nsColor:.windowBackgroundColor))
        Divider()
        dashboard
    }
    let view=NSHostingView(rootView:content.background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,.dark))
    view.appearance=NSAppearance(named:.darkAqua)
    let size=view.fittingSize; view.frame=NSRect(origin:.zero,size:size); view.layoutSubtreeIfNeeded()
    guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw DisplayFailure.unavailable }
    view.cacheDisplay(in:view.bounds,to:rep)
    guard let data=rep.representation(using:.png,properties:[:]) else { throw DisplayFailure.unavailable }
    try data.write(to:URL(fileURLWithPath:path))
}
if CommandLine.arguments.contains("--self-test") { selfTest() }
else if let i=CommandLine.arguments.firstIndex(of:"--render-dashboard-preview"),CommandLine.arguments.indices.contains(i+1) {
    try MainActor.assumeIsolated { try renderDashboardPreview(CommandLine.arguments[i+1]) }
}
else if let i=CommandLine.arguments.firstIndex(of:"--render-preview"), CommandLine.arguments.indices.contains(i+1) {
    try MainActor.assumeIsolated { try renderPreview(CommandLine.arguments[i+1]) }
}
else if let i=CommandLine.arguments.firstIndex(of:"--recover-display"), CommandLine.arguments.indices.contains(i+1) {
    do { try DisplayPower.set(CommandLine.arguments[i+1],enabled:true); print("Display active: \(DisplayPower.active()[CommandLine.arguments[i+1]] != nil)") }
    catch { print(error.localizedDescription); exit(1) }
} else if CommandLine.arguments.contains("--inspect-power") {
    print("Private API available: \(DisplayPower.supported)")
    for (key,id) in DisplayPower.all() { print(key,id,CGDisplayIsActive(id),CGDisplayVendorNumber(id),CGDisplayModelNumber(id)) }
} else if CommandLine.arguments.contains("--inspect") {
    do { let p=try DisplayEngine.snapshot().0; print(String(data:try JSONEncoder().encode(p),encoding:.utf8)!) }
    catch { print(error.localizedDescription); exit(1) }
} else {
    let app=NSApplication.shared; let delegate=Controller(); app.delegate=delegate
    app.setActivationPolicy(.accessory); app.run()
}
