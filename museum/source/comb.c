// gcc -O3 -march=native -ffast-math -fopenmp -shared -fPIC
#include <math.h>
#include <stdint.h>
static uint8_t lut[4097]; static int init=0;
static void mk(){for(int i=0;i<=4096;i++){float y=i/4096.f; float s=y<=.0031308f?y*12.92f:1.055f*powf(y,1/2.4f)-.055f; lut[i]=(uint8_t)(s*255+.5f);} init=1;}
void comb(int n,int px,const float**p,const float*w,float sat,uint8_t*o){ if(!init)mk();
 #pragma omp parallel for
 for(int b=0;b<px;b+=1024){ int e=b+1024<px?b+1024:px; float v[3072]; int m=(e-b)*3; for(int i=0;i<m;i++)v[i]=0;
  for(int k=0;k<n;k++){ const float*q=p[k]+b*3; float r=w[k*3],g=w[k*3+1],l=w[k*3+2]; if(r+g+l<=1e-6f)continue; for(int i=0;i<m;i+=3){v[i]+=q[i]*r;v[i+1]+=q[i+1]*g;v[i+2]+=q[i+2]*l;} }
  for(int i=0;i<m;i++){float x=v[i]*.8f; x=(x*(2.51f*x+.03f))/(x*(2.43f*x+.59f)+.14f); v[i]=x<0?0:x>1?1:x;}
  for(int i=0;i<m;i+=3){ float L=.2126f*v[i]+.7152f*v[i+1]+.0722f*v[i+2]; for(int c=0;c<3;c++){ float x=L+(v[i+c]-L)*sat; x=x<0?0:x>1?1:x; o[b*3+i+c]=lut[(int)(x*4096)]; } } } }
