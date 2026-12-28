import struct, sys, re, hashlib

BAD_WORDS = [b'jailbreak', b'JailBreak', b'Cydia', b'Substrate', b'MobileSubstrate']
REQUIRED = [
    b'AsyncOnAddMsg:MsgWrap:', b'AddMsg:MsgWrap:',
    b'MMServiceCenter', b'CMessageMgr', b'CMessageWrap',
    b'WCPluginsMgr', b'registerControllerWithTitle:version:controller:',
    b'WCTableViewSectionManager', b'sectionInfoDefaut', b'WCTableViewCellManager',
    b'reloadProfileTableData', b'WeixinContactInfoAssist', b'm_chatRoomContact',
    b'getAllSections', b'waToggleAIAssistant:', b'BaseMsgContentViewController', b'WAChatBarButton',
    b'GetContact', b'viewWillAppear:',
    b'UISheetPresentationController', b'WAFluidSheetViewController', b'keyboardLayoutGuide',
    b'UIAccessibilityIsReduceMotionEnabled', b'UIFontMetrics',
    b'switchCellForSel:target:title:on:', b'm_tableViewInfo', b'WeChatAI/diag.txt', b'whitelistMode',
    b'reloadTableData', b'chat/completions', b'Authorization', b'choices',
    b'rebuildMainSessions', b'updateMainSessionList', b'WAMemory', b'FormTextMsg:withText:', b'autoReplyEnabled',
    b'clearFavoriteTop', b'proactiveMessageForSession', b'BaseMsgContentLogicController',
    b'completeWithSystemPrompt:', b'handleFileHelperTestText', b'sendReplyBubbles',
    b'imageDataURIForPath:', b'imagePathFromWrap:', b'realImagePathFromWrap:', b'realVideoPathFromWrap:', b'visionEnabled', b'image_url',
    b'videoDataURIForPath:', b'videoPathFromWrap:', b'isDotsEndpoint', b'video_url',
    b'api-key', b'chat_template_kwargs', b'enable_thinking', b'anthropic-version',
    b'postAnthropicMessages:systemPrompt:maxTokens:completion:', b'image_url', b'video_url',
    b'shortenReply:', b'isEmojiSequence:',
    b'humanizationBlockForSession', b'updateMemoryForSession', b'learnStyleForSession',
    b'styleMimicEnabled', b'proactiveEnabled', b'multiBubbleEnabled',
    '补拉本机历史已禁用'.encode('utf-16-le'),
    '内置回复人设'.encode('utf-16-le'), '全能嘴替'.encode('utf-16-le'), '主动发起话题'.encode('utf-16-le'),
    '傲娇嘴硬'.encode('utf-16-le'), '毒舌吐槽'.encode('utf-16-le'), '钢铁直男'.encode('utf-16-le'),
    '中二少年'.encode('utf-16-le'), '小作精'.encode('utf-16-le'), '成熟大叔'.encode('utf-16-le'),
    '嘴硬心软，口是心非地关心你。'.encode('utf-16-le'), '都行、随缘、没关系，淡定通透。'.encode('utf-16-le'),
    '禁止用括号写表情'.encode('utf-16-le'), '（坏笑）'.encode('utf-16-le'), '（叹气）'.encode('utf-16-le'),
    '微信自带表情代码'.encode('utf-16-le'), '已清理括号表情/非微信表情'.encode('utf-16-le'),
    b'isStageDirectionText:', b'stripStageDirections:', b'sanitizeWeChatEmojiCodes:found:',
    b'isTraitId:', b'sessionTraitId:', b'setSessionTraitId:forSession:', b'currentTraitId',
    '人物性格 · 可与上方人设同时生效'.encode('utf-16-le'), '人物性格（可与上方人设同时生效）'.encode('utf-16-le'),
    '不使用人物性格'.encode('utf-16-le'), '当前人物性格：'.encode('utf-16-le'),
    '当前聊天人物性格切换'.encode('utf-16-le'), '人物性格切换'.encode('utf-16-le'),
    '文件传输助手测试: 跳过自发副本'.encode('utf-16-le'), '禁止原样复述对方的话'.encode('utf-16-le'),
    b'fileHelperCaptured',
    '文件传输助手测试'.encode('utf-16-le'), '记忆已更新'.encode('utf-16-le'), '风格学习完成'.encode('utf-16-le'),
    '图片触发: 已附带图片给模型'.encode('utf-16-le'), '图片编码: '.encode('utf-16-le'), '捕获我发送的'.encode('utf-16-le'),
    '视频触发: 已附带视频给模型'.encode('utf-16-le'), '视频编码: '.encode('utf-16-le'),
    '图片路径换用同目录文件'.encode('utf-16-le'), '图片缓存: '.encode('utf-16-le'),
    '图片路径在 ImgV2 其它目录找到'.encode('utf-16-le'), '缩略图数据无法解码'.encode('utf-16-le'),
    '尚未落盘'.encode('utf-16-le'), '刚写入磁盘'.encode('utf-16-le'), '图片解码失败'.encode('utf-16-le'),
    '多模态路由: Anthropic'.encode('utf-16-le'), 'Anthropic 多模态返回空文本'.encode('utf-16-le'),
    '绝对不要复读自己之前说过的话或句式'.encode('utf-16-le'),
    '不要只做看图描述'.encode('utf-16-le'), '最后提醒·按这个执行'.encode('utf-16-le'), '严禁这些 AI 腔'.encode('utf-16-le'), '微信聊天口吻'.encode('utf-16-le'),
    '回复长度治理'.encode('utf-16-le'), '你最近已经说过的原话'.encode('utf-16-le'), '严禁假装发图/发文件'.encode('utf-16-le'), '推断对方发这张图的目的'.encode('utf-16-le'), '推断对方发这段视频的目的'.encode('utf-16-le'),
    '人设选择'.encode('utf-16-le'), '记忆与拟人'.encode('utf-16-le'), '主动聊天'.encode('utf-16-le'),
    b'TopSessionByName:', b'vaultHiddenSessions', b'vaultFavoriteSessions',
    b'MainSessionMgr', b'favoriteTopTarget', b'canShowInMainFrame:', b'UntopSessionByName:',
    b'MMNewSessionMgr',
    '记住最近聊天会话'.encode('utf-16-le'), '当前聊天探测'.encode('utf-16-le'),
    b'WeChatAI.lastChatSession', '还没有进入过聊天'.encode('utf-16-le'),
    '密友·已 hook MainSessionMgr'.encode('utf-16-le'), '密友·取消置顶'.encode('utf-16-le'),
    '密友·已刷新会话列表'.encode('utf-16-le'),
    'AI'.encode('utf-16-le'), 'API'.encode('utf-16-le'), '人设'.encode('utf-16-le'),
    '聊天总结'.encode('utf-16-le'),
    '启用 AI 助手'.encode('utf-16-le'),
    '测试 API 连通性'.encode('utf-16-le'), '自动回复生效范围'.encode('utf-16-le'),
    '自动回复默认关闭'.encode('utf-16-le'),
    '查看诊断日志'.encode('utf-16-le'), '聊天详情注入结果'.encode('utf-16-le'),
    '密友与隐藏会话'.encode('utf-16-le'),
    '隐藏当前聊天'.encode('utf-16-le'), '恢复全部隐藏会话'.encode('utf-16-le'),
    '密友功能设置'.encode('utf-16-le'), '开启密友'.encode('utf-16-le'),
    '选择朋友'.encode('utf-16-le'), '选择群聊'.encode('utf-16-le'),
    '位好友'.encode('utf-16-le'), '个群聊'.encode('utf-16-le'), '解锁密码'.encode('utf-16-le'),
    '请牢记密码'.encode('utf-16-le'), '忘记无法找回'.encode('utf-16-le'),
    '密友·读取好友列表'.encode('utf-16-le'), '密友·密友列表已更新'.encode('utf-16-le'),
    '密友·选择器打开'.encode('utf-16-le'),
    b'getContactList:contactType:', b'getContactList:contactType:needLoadExt:', b'getContactListByTypeExt:listType:',
    b'getContactDisplayName', b'getContactByName:', b'CContactMgr',
    b'WAFriendVaultViewController', b'WAContactPickerViewController',
    b'WAChatSessionViewController', b'presentPanelForController:',
    '当前聊天设置'.encode('utf-16-le'), '自动回复当前聊天'.encode('utf-16-le'),
    '已记录的消息条数'.encode('utf-16-le'),
    '立即向当前聊天发起话题'.encode('utf-16-le'),
    b'WAConceal', b'motionEnded:withEvent:', b'UITextFieldTextDidChangeNotification',
    b'addNotificationRequest:withCompletionHandler:', b'evaluatePolicy:localizedReason:reply:', b'LAContext',
    '密友·隐藏态引擎已安装'.encode('utf-16-le'), '密友·检测到摇一摇'.encode('utf-16-le'),
    '通知已拦截'.encode('utf-16-le'), '通知已伪装'.encode('utf-16-le'),
    '密友·通讯录过滤'.encode('utf-16-le'), '密友·已 hook 摇一摇'.encode('utf-16-le'),
    '密友·已 hook 通知调度'.encode('utf-16-le'), '密友·临时解锁'.encode('utf-16-le'),
    '伪装设置'.encode('utf-16-le'), '手势与触发'.encode('utf-16-le'),
    '完全拦截'.encode('utf-16-le'), '伪装提醒'.encode('utf-16-le'), '原生提醒'.encode('utf-16-le'),
    '伪装样式'.encode('utf-16-le'), '微信离开前台'.encode('utf-16-le'), 'Face ID'.encode('utf-16-le'),
    '密友消息'.encode('utf-16-le'), '密友·已刷新通讯录视图'.encode('utf-16-le'),
    '密友·已记录通讯录数据逻辑'.encode('utf-16-le'),
    b'updateMainSessionListNotify:', b'initWithScene:delegate:sort:extendChatRoom:',
    b'ContactsDataLogic', b'isConcealed', b'reloadContacts',
    b'onTextFieldChanged:', b'FTSHomeViewController', b'FTSDetailResultViewController', b'searchBarText',
    b'UITextViewTextDidChangeNotification',
    '密友·已 hook 搜索文本回调'.encode('utf-16-le'), '密友·搜索输入与密码长度一致但不匹配'.encode('utf-16-le'),
    '密友·已记录通讯录数据逻辑(reloadContacts'.encode('utf-16-le'),
    b'sendEvent:',
    b'setSessionPersonaId:forSession:', b'sessionPersonaId:', b'WAChatPersonaPickerViewController',
    '当前聊天人设切换'.encode('utf-16-le'), '跟随全局'.encode('utf-16-le'),
    '[表情]'.encode('utf-16-le'), '忽略未处理消息类型'.encode('utf-16-le'),
    '密友·检测到标题三击'.encode('utf-16-le'), '密友·已 hook UIApplication sendEvent'.encode('utf-16-le'),
    b'jumpToHomeChatList',
    '密友·已跳转到微信首页聊天列表'.encode('utf-16-le'), '密友·收到运动事件'.encode('utf-16-le'),
    '密友·跳转首页: root='.encode('utf-16-le'), '密友·跳转首页异常'.encode('utf-16-le'),
    b'WACallGuard', b'handleInvitationInfo:withTalkingRoomID:talkingRoomKey:', b'acceptInvitationWithInfo:',
    b'handleCancelMonoMsgWithRoomID:roomKey:fromUserName:', b'callHangup', b'callAutoReply', b'callReplyText',
    '密友·已 hook 来电自动挂断'.encode('utf-16-le'), '密友·未找到 Voip 通话类'.encode('utf-16-le'),
    '密友·跳过 CContactMgr'.encode('utf-16-le'),
    '密友·收到来电邀请'.encode('utf-16-le'), '密友·来电命中密友'.encode('utf-16-le'),
    '密友·已自动挂断来电'.encode('utf-16-le'),
    '密友·挂断自动回复已安排'.encode('utf-16-le'), '密友·已发送挂断自动回复'.encode('utf-16-le'),
    '通话与挂断'.encode('utf-16-le'), '自动挂断音视频来电'.encode('utf-16-le'),
    '延时挂断'.encode('utf-16-le'), '自动回复延时'.encode('utf-16-le'),
    '挂断后自动回复'.encode('utf-16-le'), '挂断回复内容'.encode('utf-16-le'),
    b'WAUnreadGuard', b'setTabBarBadgeValue:forIndex:', b'setApplicationIconBadgeNumber:',
    b'setBadgeCount:withCompletionHandler:', b'UNUserNotificationCenter',
    b'MMTabBarController', b'NewMainTabBarViewController',
    b'callHangupV2', b'callAutoReplyV2',
    b'handleInviteMonoMsg:', b'startVoipViewByVoipMonoMsg:', b'onMonoServiceMsgHandleWithMsg:',
    b'reportIncomingCallFromUser:ofType:withMsg:isPushKit:isMultitalk:',
    b'showPushWithMessageWrap:identifier:fireDate:isFromVoipPush:shouldSilent:',
    b'Reject:withRoomId:andKey:isilink:', b'VoipUIManager',
    b'MonoServiceMsgMgr', b'processInviteMsg:', b'showLocalNotificationWithMsg:repeatVibration:silently:',
    b'showLocalNotificationWithMsg:repeatVibration:', b'openAudioWindowWithContext:', b'openVideoWindowWithContext:',
    b'closeByCancellationWithMonoMsg:',
    '密友·来电窗口['.encode('utf-16-le'), '密友·来电窗口命中密友'.encode('utf-16-le'),
    '密友·来电窗口重复触发'.encode('utf-16-le'), '密友·已拦截VoIP本地通知'.encode('utf-16-le'),
    '密友·来电参数[PushKit]'.encode('utf-16-le'), '密友·来电参数[CallKit]'.encode('utf-16-le'),
    '密友·已关闭来电界面'.encode('utf-16-le'), '密友·静默拒绝未成功'.encode('utf-16-le'),
    '密友·已 hook MonoServiceMsgMgr'.encode('utf-16-le'),
    '密友·已 hook VoipUIManager openAudioWindowWithContext:'.encode('utf-16-le'),
    '密友·已 hook VoipUIManager openVideoWindowWithContext:'.encode('utf-16-le'),
    '密友·未找到 MonoServiceMsgMgr'.encode('utf-16-le'),
    '密友·未找到 VoipUIManager（来电窗口兜底不可用）'.encode('utf-16-le'),
    '密友·已隐藏 Tab 角标'.encode('utf-16-le'), '密友·已隐藏应用图标角标'.encode('utf-16-le'), '密友·已隐藏通知中心角标'.encode('utf-16-le'),
    '密友·已 hook Tab 角标'.encode('utf-16-le'), '密友·已 hook 应用图标角标'.encode('utf-16-le'), '密友·已 hook 通知中心角标'.encode('utf-16-le'),
    '密友·通话入口['.encode('utf-16-le'), '密友·已静默拒绝来电'.encode('utf-16-le'),
    '密友·静默拒绝失败'.encode('utf-16-le'),
    '密友·已拦截通话推送通知'.encode('utf-16-le'), '密友·已拦截通话通知(CallKit)'.encode('utf-16-le'),
    '密友·已拦截通话本地推送'.encode('utf-16-le'), '密友·通知未匹配(疑似通话通知)'.encode('utf-16-le'),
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
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from('<II', d, off)
        if cmd in (0xd, 0x18, 0x80000018, 0x8000001b):  # LC_ID_DYLIB / LC_LOAD_DYLIB variants
            nameoff = struct.unpack_from('<I', d, off + 8)[0]
            end = d.find(b'\0', off + nameoff)
            s = d[off + nameoff:end].decode('utf-8', 'replace')
            if cmd == 0xd: id_name = s
            else: deps.append(s)
        off += cmdsize
    assert id_name == '@rpath/WeChatAI.dylib', 'install name unexpected: %r' % id_name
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
