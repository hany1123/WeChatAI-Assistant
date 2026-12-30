import struct, sys, hashlib

BAD_WORDS = [b'jailbreak', b'JailBreak', b'Cydia', b'Substrate', b'MobileSubstrate']

def u16(s):
    return s.encode('utf-16-le')

REQUIRED = [
    b'com.tencent.xin', b'Documents/WARiskGuard', b'config.json',
    b'spoofDeviceXml', b'spoofBundleId', b'blockConsistency', b'blockSecReport', b'blockClientCheck',
    b'fakeProductionSignature', b'fakeBundleId', b'fakeDisplayName',
    b'CFBundleIdentifier', b'CFBundleDisplayName',
    b'bundleIdentifier', b'objectForInfoDictionaryKey:',
    b'ClientCheckMgr', b'checkConsistency:', b'checkHook:', b'checkHookWithSeq:', b'reportFileConsistency:fileName:offset:bufferSize:seq:', b'addImage:', b'reportAppList:',
    b'getImageList', b'runningProcesses',
    b'OnGetNewXmlMsg:Type:MsgWrap:', b'1.0.7', b'blockGogwcs',
    b'MMClientCacheManager', b'reportExtInfo:', b'doSSReport:isBasic:', b'doDReport',
    b'doSSReportForPayCheckoutCounter', b'onManulLoginOK', b'onNewRegOK',
    b'doGetSecInfo', b'suspiciousModules', b'suspiciousPathKeywords',
    b'registerAddImageCallBack', b'WCPayTouchIDAuthHelper', b'iAPMgr', b'onPackageListUpdated:',
    u16('拦截 GOGWCS'), u16('自检 GOGWCS'), u16('自检 SecModule 空数组探针'), u16('收到 GOGWCS 通知'),
    u16('拦截检查路径下发'), u16('拦截镜像回调注册'), u16('自检 TouchID'),
    b'SecModuleManager', b'getSecInfo:', b'getSuspiciousProcessModules',
    b'getSuspiciousProcessModulesByDyld', b'getSupiciousModulesBySyscallWithProtection:maxCount:',
    b'SecDataReportUtil', b'onKindaNotify:value:', b'doReportInfo:eventName:', b'checkVpnConnect', b'checkVoipCalling', b'checkScreenRecording',
    b'DeviceInfo', b'deviceXml', b'isInSimulator', b'CAppUtil', b'isProductionSignature',
    u16('启动 WARiskGuard'), u16('已安装 hook'), u16('拦截文件一致性校验'),
    u16('镜像列表过滤'), u16('进程列表净化'), u16('SecInfo 净化'),
    u16('deviceXml 原值'), u16('deviceXml 伪装后'), u16('拦截安全上报'),
    u16('钩子安装完成'), u16('宿主原始身份'), u16('主包 NSBundle 实际类'),
    u16('未捕获异常'), '致命信号'.encode('utf-8'),
    u16('收到安全上报通知'), u16('收到 XML 分发'), u16('自检 getSecInfo'),
    u16('进入 getSecInfo hook'), u16('原实现='), u16('当前实现='), u16('使用兜底净化结果'),
    u16('兜底构造异常'), u16('未解析'), u16('getSecInfo 原实现返回'),
    b'rearmHooks', u16('巡检'), u16('重新接管'), u16('透传型钩子不自动重挂'), u16('检测到重入'),
    u16('自检 安全开关返回值'), u16('自检 isProductionSignature'), u16('自检 doReportInfo'),
    u16('自检 checkConsistency'), u16('自检 checkHook 拦截探针'), u16('拦截镜像检查'), u16('拦截文件一致性上报'), u16('addImage 过滤注入镜像'), u16('与上次相同'), u16('覆盖者='),
    b'getDeviceName', b'getDeviceModelName', b'getSystemName', b'getSystemVersion',
    b'getSecExtendInfoWithScene:',
    b'WCTuringMgr', b'reportHumenRecord', b'reportOwnerRecord', b'onAuthOK', b'onServiceInit',
    b'WARGInstallTuringHooks', b'WARTuringReportHumen', b'WARTuringReportOwner',
    u16('WCTuring 观测'), u16('自检 Turing'), u16('透传不拦截'),
]

def main(path):
    d = open(path, 'rb').read()
    magic, cputype = struct.unpack_from('<Ii', d, 0)
    assert magic == 0xfeedfacf, 'not 64-bit Mach-O'
    assert cputype == 0x100000c, 'not arm64'
    off = 32
    ncmds = struct.unpack_from('<I', d, 16)[0]
    id_name = None
    deps = []
    has_sig = False
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from('<II', d, off)
        if cmd == 0x1d:
            has_sig = True
        if cmd in (0xd, 0x18, 0x80000018, 0x8000001b):
            nameoff = struct.unpack_from('<I', d, off + 8)[0]
            end = d.find(b'\0', off + nameoff)
            s = d[off + nameoff:end].decode('utf-8', 'replace')
            if cmd == 0xd:
                id_name = s
            else:
                deps.append(s)
        off += cmdsize
    assert has_sig, 'LC_CODE_SIGNATURE missing'
    assert id_name == '@rpath/WARiskGuard.dylib', 'install name unexpected: %r' % id_name
    assert not any('CydiaSubstrate' in x or 'Substrate' in x for x in deps), 'substrate dependency found'
    for w in BAD_WORDS:
        assert w not in d, 'forbidden word found: %r' % w
    for r in REQUIRED:
        assert r in d, 'required target missing: %r' % r
    print('Mach-O arm64 OK | install_name=%s | deps=%d | size=%d | sha256=%s' %
          (id_name, len(deps), len(d), hashlib.sha256(d).hexdigest()))
    print('verify_dylib: ALL PASS')

if __name__ == '__main__':
    main(sys.argv[1])
