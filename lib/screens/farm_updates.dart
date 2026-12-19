import '../version.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// Farm Server: separate release credentials; neither business data nor old sync is modified.
class FarmUpdates {
  static const _store = FlutterSecureStorage();
  static const _slot = 'farm_server_releases_v06';
  static const program = 'zamer';
  static const appId = 'rel-zamer';
  static const version = appVersion;
  static const limit = 120 * 1024 * 1024;
  static Timer? _timer, _pairTimer;
  static const address='https://212.22.82.5';
  static const _pairSlot='farm_pair_v07';
  static const _offSlot='farm_pair_disabled_v07';
  static final pairing=ValueNotifier<String>('Подключение к серверу…');
  static final connected=ValueNotifier<bool>(false);
  static bool _pairBusy=false;
  static bool fieldReady=false;
  static VoidCallback? onPair;
  static bool hasPair(Map<String,dynamic>? c)=>c!=null && (program!='zamer'||c['field_key'] is String);
  static String newSecret(){final r=Random.secure();return List.generate(32,(_)=>r.nextInt(256).toRadixString(16).padLeft(2,'0')).join();}
  static Future<void> pair({bool retry=false}) async {
    if(_pairBusy)return;_pairBusy=true;
    try{
      final c=await config();
      connected.value=c!=null;fieldReady=c?['field_key'] is String;
      if(hasPair(c)){if(pairing.value!='Подключено'&&fieldReady)onPair?.call();pairing.value='Подключено';return;}
      if(retry){await _store.delete(key:_pairSlot);await _store.delete(key:_offSlot);}
      if(await _store.read(key:_offSlot)=='1'){pairing.value='Подключение выключено';return;}
      var secret=await _store.read(key:_pairSlot);
      if(secret==null){secret=newSecret();await _store.write(key:_pairSlot,value:secret);}
      final pin=sha256.convert(utf8.encode(secret)).toString().substring(0,8).toUpperCase();
      pairing.value='Код заявки: $pin. Подтвердите в Farm Server → Подключение программ.';
      final r=await request(c?['url'] as String? ?? address,'/api/v1/pair',body:{'secret':secret,'program':program,'device':Platform.isWindows?'Замер поля Windows':'Замер поля Android','version':version});
      if(await _store.read(key:_pairSlot)!=secret||await _store.read(key:_offSlot)=='1')return;
      if(r['state']=='connected'){
        final keys=r['keys'] as Map;
        if(keys[appId] is! String||r['update_app']!=appId||(program=='zamer'&&keys['zamer-data'] is! String))throw const FormatException('Неполные настройки сервера');
        await _store.write(key:_slot,value:jsonEncode({'url':c?['url']??address,'key':keys[appId],'public':r['release_public_key']??c?['public']??'','field_key':keys['zamer-data']}));
        await _store.delete(key:_pairSlot);
        fieldReady=keys['zamer-data'] is String;connected.value=true;pairing.value='Подключено';onPair?.call();
      }else if(r['state']=='denied'||r['state']=='expired'){
        pairing.value=r['state']=='denied'?'Заявка отклонена':'Срок заявки истёк';
      }
    }catch(_){pairing.value='Сервер пока недоступен. Повторим автоматически.';}
    finally{_pairBusy=false;}
  }
  static Future<Map<String,dynamic>?> config() async {
    final s=await _store.read(key:_slot);
    return s==null?null:Map<String,dynamic>.from(jsonDecode(s) as Map);
  }
  static Uri endpoint(String address,String path) {
    final u=Uri.parse(address);
    if(u.scheme!='https'||u.host.isEmpty||u.userInfo.isNotEmpty|| (u.path.isNotEmpty&&u.path!='/')||u.hasQuery||u.hasFragment) {
      throw const FormatException('Нужен HTTPS адрес без пути');
    }
    return u.replace(path:path);
  }
  static Future<Map<String,dynamic>> request(String address,String path,{String? token,Map<String,dynamic>? body,String? method}) async {
    final client=HttpClient()..connectionTimeout=const Duration(seconds:15);
    try {
      final q=await client.openUrl(method??(body==null?'GET':'POST'),endpoint(address,path));
      q.followRedirects=false;
      if(token!=null)q.headers.set('Authorization','Bearer $token');
      if(body!=null){q.headers.contentType=ContentType.json;q.write(jsonEncode(body));}
      final r=await q.close().timeout(const Duration(seconds:20));
      if(r.statusCode!=200)throw HttpException('Сервер: HTTP ${r.statusCode}');
      final b=await utf8.decoder.bind(r).join().timeout(const Duration(seconds:20));
      return Map<String,dynamic>.from(jsonDecode(b) as Map);
    } finally {client.close(force:true);}
  }
  static Future<void> enroll(String raw) async {
    final d=Map<String,dynamic>.from(jsonDecode(raw) as Map);
    if(d['program']!=program)throw const FormatException('Файл предназначен для другой программы');
    final server=d['url'] as String;
    final public=d['release_public_key'] as String;
    if(!public.contains('<RSAKeyValue>')||public.length>8192)throw const FormatException('Нет ключа подписи');
    final r=await request(server,'/api/v1/enroll',body:{'code':d['code'],'device':d['device']??program,'program':program});
    final token=(r['keys'] as Map)[appId];
    if(token is! String||r['update_app']!=appId)throw const FormatException('Неверный ключ выпуска');
    await _store.write(key:_slot,value:jsonEncode({'url':server,'key':token,'public':public}));
    await _store.delete(key:_pairSlot);await _store.delete(key:_offSlot);connected.value=true;
    try{await beat();}catch(_){}
  }
  static Future<void> disconnect() async {
    await _store.write(key:_offSlot,value:'1');await _store.delete(key:_pairSlot);
    await _store.delete(key:_slot);fieldReady=false;connected.value=false;pairing.value='Подключение выключено';
  }
  static Future<void> beat() async {
    final c=await config();if(c==null)return;
    await request(c['url'] as String,'/api/v1/apps/$appId/heartbeat',token:c['key'] as String,body:{'version':version,'program':program});
  }
  static void start() {
    if(!Platform.isAndroid&&!Platform.isWindows)return;
    Future<void> quiet() async {try{await beat();}catch(_){}}
    unawaited(quiet());_timer??=Timer.periodic(const Duration(minutes:10),(_)=>unawaited(quiet()));
    unawaited(pair());_pairTimer??=Timer.periodic(const Duration(seconds:15),(_)=>unawaited(pair()));
  }
  static List<int> numbers(String s)=>RegExp(r'\d+').allMatches(s).map((m)=>int.parse(m[0]!)).toList();
  static bool newer(String s) {
    final a=numbers(s),b=numbers(version);
    for(var i=0;i<a.length||i<b.length;i++){final x=i<a.length?a[i]:0,y=i<b.length?b[i]:0;if(x!=y)return x>y;}return false;
  }
  static Future<Map<String,dynamic>> latest() async {
    final c=await config();if(c==null)throw StateError('Сначала подключите программу');
    await beat();
    return request(c['url'] as String,'/api/v1/apps/$appId/releases/stable',token:c['key'] as String);
  }
  static BigInt big(List<int> bytes){var n=BigInt.zero;for(final b in bytes){n=(n<<8)|BigInt.from(b);}return n;}
  static String hex(List<int> bytes)=>bytes.map((b)=>b.toRadixString(16).padLeft(2,'0')).join();
  static void verify(String xml,String signature,List<int> digest) {
    final m=RegExp(r'^\s*<RSAKeyValue><Modulus>([A-Za-z0-9+/=]+)</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>\s*$').firstMatch(xml);
    if(m==null)throw const FormatException('Недействительный публичный ключ');
    final n=base64Decode(m[1]!),sig=base64Decode(signature);
    if(n.length<256||n.length>512||sig.length!=n.length||big(sig)>=big(n))throw const FormatException('Недействительная подпись');
    final actual=big(sig).modPow(BigInt.from(65537),big(n)).toRadixString(16).padLeft(n.length*2,'0');
    final info='3031300d060960864801650304020105000420${hex(digest)}';
    final padding=List.filled(n.length-3-info.length~/2,'ff').join();
    if(actual!='0001${padding}00$info')throw const FormatException('Цифровая подпись не совпала');
  }
  static Future<File> download(Map<String,dynamic> m,void Function(double) progress) async {
    final c=await config();if(c==null)throw StateError('Нет подключения');
    final id=m['file'] as String, length=m['size'] as int;
    if(!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}$').hasMatch(id)||length<=0||length>limit||!newer(m['version'] as String))throw const FormatException('Некорректный выпуск');
    final folder=Directory('${(await getTemporaryDirectory()).path}/updates');await folder.create(recursive:true);
    final tmp=File('${folder.path}/farm_update.part'),result=File('${folder.path}/farm_update.apk');
    final client=HttpClient()..connectionTimeout=const Duration(seconds:20);
    try {
      final q=await client.getUrl(endpoint(c['url'] as String,'/api/v1/apps/$appId/files/$id'));q.followRedirects=false;q.headers.set('Authorization','Bearer ${c['key']}');
      final r=await q.close().timeout(const Duration(seconds:30));
      if(r.statusCode!=200)throw HttpException('Загрузка: HTTP ${r.statusCode}');
      var received=0; final out=tmp.openWrite();
      try {
        await for(final chunk in r.timeout(const Duration(seconds:45))){
          received+=chunk.length;if(received>length)throw const FormatException('Размер превышен');
          out.add(chunk);await out.flush();progress(received/length);
        }
      }finally{await out.close();}
      final hash=await sha256.bind(tmp.openRead()).first;
      if(received!=length||hash.toString()!=m['sha256'])throw const FormatException('Контрольная сумма не совпала');
      verify(c['public'] as String,m['signature'] as String,hash.bytes);
      if(await result.exists())await result.delete();
      return tmp.rename(result.path);
    }finally{client.close(force:true);if(await tmp.exists())await tmp.delete();}
  }
  static Future<String> install(File file) async {
    return (await const MethodChannel('fm/native').invokeMethod<String>('installApk',{'path':file.path}))??'error';
  }
}
class FarmUpdatePage extends StatefulWidget {
  const FarmUpdatePage({super.key});
  @override State<FarmUpdatePage> createState()=>_FarmUpdatePageState();
}
class _FarmUpdatePageState extends State<FarmUpdatePage> {
  final input=TextEditingController();bool busy=false,connected=false;String status='';Map<String,dynamic>? release;File? apk;double? progress;
  @override void initState(){super.initState();FarmUpdates.connected.addListener(refresh);FarmUpdates.pairing.addListener(refresh);FarmUpdates.config().then((v){if(mounted)setState(()=>connected=v!=null);});unawaited(FarmUpdates.pair());}
  void refresh(){if(mounted)setState(()=>connected=FarmUpdates.connected.value);}
  @override void dispose(){FarmUpdates.connected.removeListener(refresh);FarmUpdates.pairing.removeListener(refresh);input.dispose();super.dispose();}
  Future<void> run(Future<void> Function() fn) async {
    if(busy)return;setState(()=>busy=true);
    try{await fn();}catch(e){if(mounted)setState(()=>status='Ошибка: $e');}
    finally{if(mounted)setState(()=>busy=false);}
  }
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('Farm Server')),body:ListView(padding:const EdgeInsets.all(18),children:[
    Text('Установлена версия ${FarmUpdates.version}',style:Theme.of(context).textTheme.titleMedium),
    Text(connected?'Сервер подключён':'Подключение к серверу хозяйства'),
    if(!FarmUpdates.hasPair(connected?{'field_key':FarmUpdates.fieldReady?'yes':null}:null))...[
      Text(FarmUpdates.pairing.value),
      FilledButton(onPressed:busy?null:()=>run(()=>FarmUpdates.pair()),child:const Text('Проверить подключение')),
      if(FarmUpdates.pairing.value.contains('отклонена')||FarmUpdates.pairing.value.contains('истёк')||FarmUpdates.pairing.value.contains('выключено'))
        OutlinedButton(onPressed:busy?null:()=>run(()=>FarmUpdates.pair(retry:true)),child:const Text('Новая заявка')),
    ],
    if(!connected)...[
      ExpansionTile(title:const Text('Подключение по файлу (резервный способ)'),children:[
      TextField(controller:input,obscureText:false,maxLines:5,decoration:const InputDecoration(labelText:'Настройки подключения JSON')),
      FilledButton(onPressed:busy?null:()=>run(()async{await FarmUpdates.enroll(input.text);input.clear();if(mounted)setState((){connected=true;status='Подключено';});}),child:const Text('Подключить'))])],
    if(connected)...[
      if(Platform.isAndroid) FilledButton(onPressed:busy?null:()=>run(()async{final r=await FarmUpdates.latest();if(mounted)setState((){release=r;apk=null;progress=null;status=FarmUpdates.newer(r['version'] as String)?'Доступна версия ${r['version']}':'Обновлений нет';});}),child:const Text('Проверить обновления')),
      if(release!=null&&FarmUpdates.newer(release!['version'] as String))
        FilledButton(onPressed:busy?null:()=>run(()async{final f=await FarmUpdates.download(release!,(p){if(mounted)setState(()=>progress=p);});if(mounted)setState((){apk=f; status='Подпись проверена. Можно установить.';});}),child:const Text('Скачать и проверить')),
      if(apk!=null) FilledButton(onPressed:busy?null:()=>run(()async{final r=await FarmUpdates.install(apk!);if(mounted)setState(()=>status=r=='perm'?'Разрешите установку из этого приложения и нажмите повторно':r=='ok'?'Подтвердите установку в Android':r);}),child:const Text('Установить')),
      OutlinedButton(onPressed:busy?null:()=>run(()async{await FarmUpdates.disconnect();if(mounted)setState((){connected=false;release=null;apk=null;status='Отключено';});}),child:const Text('Отключить'))
    ],
    if(busy)LinearProgressIndicator(value:progress),if(status.isNotEmpty)Padding(padding:const EdgeInsets.all(8),child:Text(status)),
    const Text('После подтверждения поля и работа хозяйства синхронизируются через Farm Server. Настройки облака сохранены для прежнего способа обмена.')
  ]));
}
