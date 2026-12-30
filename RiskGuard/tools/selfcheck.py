import os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'src')
files = sorted(f for f in os.listdir(SRC) if f.endswith(('.m', '.h')))
assert files, 'no source files'

bad = ['jailbreak', 'JailBreak', 'Cydia', 'Substrate', '%hook', 'MSHook', 'HBLog']
needles = [
    'WARGDiagLog', 'WARGInstallOne', 'WARGLoadConfig', 'WARGReplaceTag', 'WARGIsSuspiciousImagePath',
    'config.json', 'com.tencent.xin', 'WARiskGuard/diag.txt',
    'ClientCheckMgr', 'checkConsistency:', 'checkHook:', 'checkHookWithSeq:', 'reportFileConsistency:fileName:offset:bufferSize:seq:', 'addImage:', 'reportAppList:', 'getImageList', 'runningProcesses',
    'SecModuleManager', 'getSecInfo:', 'getSuspiciousProcessModules', 'getSuspiciousProcessModulesByDyld',
    'getSupiciousModulesBySyscallWithProtection:maxCount:',
    'SecDataReportUtil', 'onKindaNotify:value:', 'doReportInfo:eventName:', 'checkVpnConnect', 'checkVoipCalling', 'checkScreenRecording',
    'OnGetNewXmlMsg:Type:MsgWrap:', 'WARGRunSelfTest', '自检 getSecInfo',
    'DeviceInfo', 'deviceXml', 'isInSimulator', 'CAppUtil', 'isProductionSignature',
    'bundleIdentifier', 'objectForInfoDictionaryKey:', 'CFBundleIdentifier', 'CFBundleDisplayName',
    'spoofDeviceXml', 'spoofBundleId', 'blockConsistency', 'blockSecReport', 'blockClientCheck', 'fakeProductionSignature',
    'fakeBundleId', 'fakeDisplayName', 'k50', 'k51', 'k33',
    '启动 WARiskGuard', '已安装 hook', '拦截文件一致性校验', '镜像列表过滤', '进程列表净化',
    'SecInfo 净化', 'deviceXml 原值', 'deviceXml 伪装后', '拦截安全上报', '钩子安装完成',
    '宿主原始身份', '主包 NSBundle 实际类', '未捕获异常', '致命信号',
    '收到安全上报通知', '收到 XML 分发', '拦截镜像检查', '拦截文件一致性上报', 'addImage 过滤注入镜像', '1.0.7',
    'blockGogwcs', 'MMClientCacheManager', 'reportExtInfo:', 'doSSReport:', 'doSSReport:isBasic:', 'doDReport',
    'doSSReportForPayCheckoutCounter', 'onManulLoginOK', 'onNewRegOK', '拦截 GOGWCS', '收到 GOGWCS 通知',
    'GOGWCS 手动登录事件', 'GOGWCS 新注册事件', '自检 GOGWCS', '自检 SecModule 空数组探针',
    'doGetSecInfo', 'suspiciousModules', 'suspiciousPathKeywords', 'getSecExtendInfoWithScene:',
    'registerAddImageCallBack', '拦截镜像回调注册', 'isDevice', 'cannotPurchaseDueto', 'WCPayTouchIDAuthHelper',
    'iAPMgr', 'onPackageListUpdated:', '拦截检查路径下发', '自检 TouchID', 'WARGReturnEmptyStringArg',
    'WARGVoidNoOp', 'WARGBlockOnPackageListUpdated', 'WARGInstallPayHooks', 'WARGInstallGogwcsHooks',
    'WCTuringMgr', 'onServiceInit', 'onAuthOK', 'reportHumenRecord', 'reportOwnerRecord', 'WCTuring 观测',
    '自检 Turing', 'WARGInstallTuringHooks', 'WARTuringOnServiceInit', 'WARTuringOnAuthOK', 'WARTuringReportHumen', 'WARTuringReportOwner',
    'gOrigTuringReportHumen', 'gOrigTuringReportOwner', '透传不拦截',
    '与上次相同', '覆盖者=', 'lastHijack',
    '进入 getSecInfo hook', '原实现=', '当前实现=', '使用兜底净化结果', '兜底构造异常', '未解析', 'WARGFallbackSecInfo', 'WARGImageOfIMP', 'rearmHooks', 'WARGCheckHooks', 'WARGGHookRec',
    '巡检', '重新接管', '透传型钩子不自动重挂', '检测到重入', '自检 安全开关返回值',
    '自检 isProductionSignature', '自检 doReportInfo 拦截探针', '自检 checkConsistency 拦截探针', '自检 checkHook 拦截探针',
    'method_setImplementation', 'constructor', 'dispatch_once',
]

all_text = ''
problems = []
for f in files:
    p = os.path.join(SRC, f)
    s = open(p, 'r', encoding='utf-8').read()
    all_text += s + '\n'
    for w in bad:
        if w in s:
            problems.append('%s: forbidden %s' % (f, w))
    for ch, op, cl in [('{}', '{', '}'), ('()', '(', ')'), ('[]', '[', ']')]:
        clean = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', '', s)
        if clean.count(op) != clean.count(cl):
            problems.append('%s: unbalanced %s (%d vs %d)' % (f, ch, clean.count(op), clean.count(cl)))
    for imp in re.findall(r'#import\s+"([^"]+)"', s):
        if not os.path.exists(os.path.join(SRC, imp)):
            problems.append('%s: missing import %s' % (f, imp))

for n in needles:
    if n not in all_text:
        problems.append('missing target: %s' % n)

mk = open(os.path.join(ROOT, 'Makefile'), encoding='utf-8').read()
assert 'WARiskGuard_FILES = $(wildcard src/*.m)' in mk, 'Makefile must compile pure .m only'
assert '@rpath/WARiskGuard.dylib' in mk, 'Makefile install name missing'

if problems:
    print('SELFCHECK FAILED:')
    for p in problems:
        print('  -', p)
    sys.exit(1)
print('selfcheck: %d files, %d targets, ALL PASS' % (len(files), len(needles)))
