import os
import zipfile

def zipdir(path, ziph):
    for root, dirs, files in os.walk(path):
        for file in files:
            abs_path = os.path.join(root, file)
            # Use forward slashes for ZIP entries
            rel_path = os.path.relpath(abs_path, path).replace('\\', '/')
            ziph.write(abs_path, rel_path)

zip_path = 'c:/Users/keaidang/Desktop/gateway/transparent_gateway.zip'
source_dir = 'c:/Users/keaidang/Desktop/gateway/transparent_gateway'

if os.path.exists(zip_path):
    os.remove(zip_path)

zipf = zipfile.ZipFile(zip_path, 'w', zipfile.ZIP_DEFLATED)
zipdir(source_dir, zipf)
zipf.close()
print("Zip compiled successfully with forward slashes!")
