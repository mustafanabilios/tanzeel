import sherpa_onnx, soundfile as sf, numpy as np, sys
D='kokoro-multi-lang-v1_0/'
c=sherpa_onnx.OfflineTtsConfig(model=sherpa_onnx.OfflineTtsModelConfig(kokoro=sherpa_onnx.OfflineTtsKokoroModelConfig(model=D+'model.onnx',voices=D+'voices.bin',tokens=D+'tokens.txt',data_dir=D+'espeak-ng-data',dict_dir=D+'dict',lexicon=D+'lexicon-gb-en.txt'),num_threads=1,provider='cpu'),max_num_sentences=1)
T=sherpa_onnx.OfflineTts(c)
def say(t,sid=26,speed=.92):
    a=T.generate(t,sid=sid,speed=speed); return np.array(a.samples),a.sample_rate
if __name__=='__main__':
    print(T.num_speakers)
    for n,s in dict(daniel=24,fable=25,george=26,lewis=27).items():
        x,r=say('Welcome to the Museum of Unfinished Files. And this one, is Tanzeel. It is empty. It finished.',s); sf.write(f'aud_{n}.wav',x,r); print(n,len(x)/r)
