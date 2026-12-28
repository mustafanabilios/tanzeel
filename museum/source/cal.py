import json,csv,datetime as dt
APP='https://apps.apple.com/app/tanzeel-files/id6840929992'
V='X, Threads, IG Reels, TikTok, YouTube Shorts'; S='X, Threads, Instagram feed'
R=[]
def a(date,time,theme,kind,asset,cap,pf=None,link=False):
    R.append(dict(date=date,time_utc=time,theme=theme,kind=kind,asset=asset,platforms=pf or (V if kind=='video' else S),caption=cap+(f'\n{APP}' if link else '')))
f='films/'; p='posters/'; c='placards/'
# teaser
a('2026-12-29','17:00','Teaser','image',p+'opens-1-january.jpg','A new museum opens on 1 January.\n\nIts collection is entirely unfinished.')
a('2026-12-30','17:00','Teaser','video',f+'teaser-opens-1-january.mp4','For every file that never made it.\n\nThe Museum of Unfinished Files. Opens 1 January. #FinishEveryFile')
a('2026-12-31','15:00','Teaser','text','','New year, same 97%.\n\nWhat percentage did your worst file die at? Reply with the number. The museum is collecting.','X, Threads')
# opening
a('2027-01-01','13:00','OPENING','video',f+'00-the-museum.mp4','Welcome to the Museum of Unfinished Files.\n\nPlease do not touch the exhibits. They have been through enough.',link=True)
a('2027-01-01','20:00','OPENING','image',p+'tanzeel.jpg','Our own plinth is empty.\n\nWe tried to exhibit a file. It finished.')
a('2027-01-02','15:00','Donations open','image',c+'donate.jpg','The museum accepts donations.\n\nReply with the file you lost and the percentage it reached. We will write its placard.')
a('2027-01-03','15:00','Donations','reply','','Post 3 placards made from yesterday\'s replies (use the Placard Maker). Real replies only, and ask before showing a name.','X, Threads')
# exhibits
def ex(d0,n,film,poster,plac,t1,t2,t3,link=True):
    D=dt.date.fromisoformat(d0); s=lambda k:(D+dt.timedelta(days=k)).isoformat()
    a(s(-1),'17:00',f'Exhibit {n}','image',poster,t1); a(s(0),'13:00',f'Exhibit {n}','video',film,t2,link=link); a(s(1),'15:00',f'Exhibit {n}','image',plac,t3)
ex('2027-01-05',1,f+'01-ninety-seven.mp4',p+'97.jpg',c+'97.jpg','Exhibit No. 97 goes on display tomorrow.\n\nIt has been almost there for some time.','“97%.” Artist unknown. Light on hope.\n\nWith all due respect, we finish ours. When the connection drops, Tanzeel waits, then carries on from where it stopped.','Critics called it “so close”.')
ex('2027-01-09',2,f+'02-please-keep-this-app-open.mp4',p+'keep-open.jpg',c+'keep-open.jpg','Tomorrow, a durational work.\n\nVisitors are asked not to lock the screen.','“Please Keep This App Open.” It has not slept since Tuesday.\n\nWith all due respect, ours is allowed to sleep. Lock your phone, Tanzeel keeps going.','The artist asks that you keep looking at it. All night, if possible.')
ex('2027-01-13',3,f+'03-link-expired.mp4',p+'link.jpg',c+'link.jpg','New acquisition: “Link”. Bronze.\n\nPlease hurry.','“Link.” Bronze. It lasted twenty minutes.\n\nWith all due respect, no. Paste a fresh link to the same file and Tanzeel Pro carries on from where it stopped.','Visitors are kindly asked to start again from the beginning.\n\n(Not with Tanzeel Pro.)')
ex('2027-01-17',4,f+'04-patience.mp4',p+'patience.jpg',c+'patience.jpg','Tomorrow: “Patience”.\n\nSand, glass, one connection. Running time varies.','“Patience.” The museum recommends bringing lunch.\n\nWith all due respect, we brought sixteen. Up to 16 connections for one file, with Tanzeel Pro.','One connection is a lovely way to spend an evening.\n\nReal speed depends on the server and your network. The lunch is optional.')
ex('2027-01-21',5,f+'05-final-final-v3.mp4',p+'zip.jpg',c+'zip.jpg','Arriving tomorrow in marble: final_FINAL_v3.zip\n\nWe do not know what is inside either.','“final_FINAL_v3.zip.” Marble. To open it, kindly find a second app.\n\nOr, one tap.','There is always a v4.')
ex('2027-01-25',6,f+'06-eight-ads-and-a-file.mp4',p+'ads.jpg',c+'ads.jpg','Our busiest room opens tomorrow.\n\nThe close button is in the top right. Good luck.','“Eight Ads and a File.” Mixed media. The file is believed to be in the middle.\n\nWith all due respect, we only hung the file. No ads. No account.','Can you find the file? Most visitors leave before they do.')
# between exhibits
a('2027-01-07','15:00','Donations','reply','','Placards from this week\'s replies (Placard Maker). Real replies only.','X, Threads')
a('2027-01-11','15:00','Visitors','text','','Museum rules:\n\n1. Do not touch the 97%.\n2. Do not lock the phone.\n3. Do not ask the link how it is feeling.','X, Threads')
a('2027-01-11','19:00','Community','manual','reddit','r/iosapps: a short, honest developer post about the campaign and the app. You post it yourself. Text in COPY.md.','Manual')
a('2027-01-15','15:00','Replay','video',f+'00-the-museum.mp4','Two weeks open. Attendance is excellent. Completion remains low.\n\nThe Museum of Unfinished Files.')
a('2027-01-15','19:00','Donations','reply','','Placards from this week\'s replies (Placard Maker). Real replies only.','X, Threads')
a('2027-01-19','15:00','Founder','text','','I built Tanzeel from my phone. No Mac, no desktop.\n\nSo when a big file died at 97%, I took it personally. The museum is how I am coping.','X, Threads')
a('2027-01-23','15:00','Visitors','image',p+'gallery.jpg','Every room in the museum has something in common.\n\nNothing in it finished.')
a('2027-01-27','15:00','Donations','reply','','Best donation of the month gets its own poster (Placard Maker, story size). Real reply, with permission.','X, Threads')
a('2027-01-28','15:00','Closing soon','text','','A small problem at the museum.\n\nWe are running out of unfinished files.','X, Threads')
a('2027-01-29','15:00','Closing soon','video',f+'01-ninety-seven.mp4','Last chance to see 97%.\n\nIt has asked us to say it is still almost there.')
a('2027-01-30','17:00','Closing soon','image',p+'closing.jpg','The museum closes tomorrow.\n\nThis space is available.')
a('2027-01-31','13:00','CLOSING','video',f+'07-closing-time.mp4','We have run out of unfinished files.\n\nThank you for your patience. You won’t be needing it.\n\nKindly exit through the App Store.',link=True)
R.sort(key=lambda r:(r['date'],r['time_utc']))
bad=['download','torrent',' free','trial','$','price','youtube.com','instagram.com']
for r in R:
    t=r['caption'].lower(); assert not any(b in t for b in bad),r
    if 'X' in r['platforms'].split(', ') and r['kind']!='manual' and r['kind']!='reply':
        n=len(r['caption'].replace(APP,'x'*23)); assert n<=280,(n,r['caption'])
json.dump(R,open('calendar.json','w'),indent=1,ensure_ascii=False)
w=csv.DictWriter(open('calendar.csv','w',newline=''),fieldnames=list(R[0])); w.writeheader(); w.writerows(R); print(len(R),'posts',R[0]['date'],R[-1]['date']); from collections import Counter; print(Counter(r['kind'] for r in R)); print({d:n for d,n in Counter(r['date'] for r in R).items() if n>2})
